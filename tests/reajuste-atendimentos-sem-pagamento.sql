-- Executar em um banco descartável com as migrações aplicadas.
BEGIN;

DO $$
DECLARE
  admin uuid := gen_random_uuid();
  operacional uuid := gen_random_uuid();
  cliente uuid := gen_random_uuid();
  pet uuid := gen_random_uuid();
  hoje date := (statement_timestamp() AT TIME ZONE 'America/Sao_Paulo')::date;
  compareceu uuid := gen_random_uuid();
  negociado uuid := gen_random_uuid();
  pronto uuid := gen_random_uuid();
  historico uuid := gen_random_uuid();
  pago uuid := gen_random_uuid();
  cancelado uuid := gen_random_uuid();
  plano_antigo uuid := gen_random_uuid();
  plano_atual uuid := gen_random_uuid();
  parcial uuid := gen_random_uuid();
  convertido uuid := gen_random_uuid();
  novo_atendimento uuid := gen_random_uuid();
  extra uuid := gen_random_uuid();
  outra_frequencia uuid := gen_random_uuid();
  dados jsonb;
  resposta jsonb;
  frequencia_teste text;
BEGIN
  INSERT INTO public.perfis(id, perfil) VALUES (admin, 'admin'), (operacional, 'operacional');
  PERFORM set_config('request.jwt.claim.sub', admin::text, true);
  INSERT INTO public.pets(id, cliente_id, nome, frequencia, valor_total)
  VALUES (pet, cliente, 'Avulso de teste', 'Avulso', 140);

  INSERT INTO public.agendamentos(id, pet_id, data, plano, status, pagamento_status, valor_total)
  VALUES (compareceu, pet, hoje, 'Avulso', 'Concluído', 'Pendente', 140),
    (pronto, pet, hoje, 'Avulso', 'Pronto', 'Pendente', 140),
    (negociado, pet, hoje + 1, 'Avulso', 'Agendado', 'Pendente', 130),
    (historico, pet, hoje - 1, 'Avulso', 'Compareceu', 'Pendente', 140),
    (pago, pet, hoje, 'Avulso', 'Concluído', 'Pendente', 140),
    (cancelado, pet, hoje, 'Avulso', 'Cancelado', 'Pendente', 140);

  INSERT INTO public.atendimentos(agendamento_id, pet_id, data, valor, forma_pagamento, data_pagamento)
  VALUES (compareceu, pet, hoje, 140, NULL, NULL),
    (historico, pet, hoje - 1, 140, NULL, NULL),
    (pago, pet, hoje, 140, 'Pix', hoje);
  INSERT INTO public.servicos_extras_agendamento(id, pet_id, agendamento_id, valor, pagamento_status)
  VALUES (extra, pet, compareceu, 25, 'Pendente');

  dados := jsonb_build_object('cliente_id', cliente, 'nome', 'Avulso de teste',
    'frequencia', 'Avulso', 'valor_total', 150);
  PERFORM set_config('request.jwt.claim.sub', operacional::text, true);
  BEGIN
    PERFORM public.salvar_reajuste_pet_v2_agrominas(pet, 140, dados, true);
    RAISE EXCEPTION 'Usuário operacional conseguiu reajustar.';
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM <> 'Permissão administrativa necessária.' THEN RAISE; END IF;
  END;
  PERFORM set_config('request.jwt.claim.sub', admin::text, true);

  resposta := public.salvar_reajuste_pet_v2_agrominas(pet, 140, dados);
  IF NOT (resposta @> '{"valor_anterior":140,"valor_novo":150,"atualizados":2,"preservados":4,
      "motivos":{"anterior":1,"financeiro":1,"cancelado":1,"valor_individual":1}}')
    OR (SELECT valor FROM public.atendimentos WHERE agendamento_id = compareceu) IS DISTINCT FROM 150
    OR (SELECT valor_total FROM public.agendamentos WHERE id = compareceu) IS DISTINCT FROM 150
    OR (SELECT valor_total FROM public.agendamentos WHERE id = pronto) IS DISTINCT FROM 150
    OR (SELECT valor_total FROM public.agendamentos WHERE id = negociado) IS DISTINCT FROM 130 THEN
    RAISE EXCEPTION 'Sincronização inicial incorreta: %', resposta;
  END IF;
  IF EXISTS (SELECT 1 FROM public.agendamentos WHERE id IN (historico, pago, cancelado) AND valor_total <> 140)
    OR EXISTS (SELECT 1 FROM public.atendimentos WHERE agendamento_id IN (historico, pago) AND valor <> 140)
    OR (SELECT valor FROM public.servicos_extras_agendamento WHERE id = extra) IS DISTINCT FROM 25 THEN
    RAISE EXCEPTION 'Um valor protegido foi alterado.';
  END IF;

  -- Reproduz valor já salvo no cadastro, com cópia antiga na Agenda.
  UPDATE public.agendamentos SET valor_total = 140 WHERE id = compareceu;
  UPDATE public.atendimentos SET valor = 140 WHERE agendamento_id = compareceu;
  resposta := public.salvar_reajuste_pet_v2_agrominas(pet, 150, dados);
  IF NOT (resposta @> '{"atualizados":0,"motivos":{"mesmo_valor":0}}') THEN
    RAISE EXCEPTION 'Reaplicação sem confirmação: %', resposta;
  END IF;
  resposta := public.salvar_reajuste_pet_v2_agrominas(pet, 150, dados, true);
  IF NOT (resposta @> '{"atualizados":2,"preservados":4,"valores_anteriores":[140,130]}')
    OR NOT EXISTS (SELECT 1 FROM public.reajustes_agendamentos_agrominas r
      WHERE r.pet_id = pet AND r.confirmacao_explicita
        AND r.alteracoes @> jsonb_build_array(jsonb_build_object(
          'agendamento_id', compareceu, 'valor_agendamento_anterior', 140, 'valor_atendimento_anterior', 140))) THEN
    RAISE EXCEPTION 'Reaplicação confirmada incorreta: %', resposta;
  END IF;
  resposta := public.salvar_reajuste_pet_v2_agrominas(pet, 150, dados, true);
  IF NOT (resposta @> '{"atualizados":0,"preservados":6,"motivos":{"ja_sincronizado":3}}') THEN
    RAISE EXCEPTION 'A repetição deveria ser idempotente: %', resposta;
  END IF;

  INSERT INTO public.atendimentos(id, agendamento_id, pet_id, data, valor)
  VALUES (novo_atendimento, pronto, pet, hoje, 140);
  IF (SELECT valor FROM public.atendimentos WHERE id = novo_atendimento) IS DISTINCT FROM 150 THEN
    RAISE EXCEPTION 'O comparecimento usou o preço antigo da tela.';
  END IF;
  BEGIN
    INSERT INTO public.atendimentos(agendamento_id, pet_id, data, valor) VALUES (pronto, pet, hoje, 150);
    RAISE EXCEPTION 'Um segundo comparecimento foi inserido.';
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM <> 'Já existe atendimento para este agendamento. Atualize a Agenda.' THEN RAISE; END IF;
  END;

  FOREACH frequencia_teste IN ARRAY ARRAY['Mensal', 'Quinzenal'] LOOP
    pet := gen_random_uuid();
    plano_antigo := gen_random_uuid();
    plano_atual := gen_random_uuid();
    parcial := gen_random_uuid();
    convertido := gen_random_uuid();
    outra_frequencia := gen_random_uuid();
    INSERT INTO public.pets(id, cliente_id, nome, frequencia, valor_total)
      VALUES (pet, cliente, 'Plano de teste', frequencia_teste, 180);
    INSERT INTO public.agendamentos(id, pet_id, ciclo, data, plano, status, pagamento_status, valor_total)
    VALUES (plano_antigo, pet, 1, hoje - 1, frequencia_teste, 'Concluído', 'Pendente', 180),
      (plano_atual, pet, 1, hoje, frequencia_teste, 'Compareceu', 'Pendente', 180),
      (parcial, pet, 2, hoje + 1, frequencia_teste, 'Agendado', 'Pendente', 180),
      (convertido, pet, 3, hoje, frequencia_teste, 'Pronto', 'Pendente', 180),
      (outra_frequencia, pet, 4, hoje, 'Avulso', 'Pronto', 'Pendente', 80);
    INSERT INTO public.atendimentos(agendamento_id, pet_id, data, valor)
      VALUES (plano_atual, pet, hoje, 180);
    INSERT INTO public.pagamentos_planos(pet_id, ciclo, valor, forma_pagamento, data_pagamento)
      VALUES (pet, 2, 60, 'Pix', hoje);
    INSERT INTO public.conversoes_avulso_plano(pet_id, agendamento_avulso_id, ciclo, plano_destino, valor_plano, credito_avulso)
      VALUES (pet, convertido, 3, frequencia_teste, 180, 50);

    dados := jsonb_build_object('cliente_id', cliente, 'nome', 'Plano de teste',
      'frequencia', frequencia_teste, 'valor_total', 195);
    resposta := public.salvar_reajuste_pet_v2_agrominas(pet, 180, dados);
    IF NOT (resposta @> '{"atualizados":1,"preservados":3,
         "motivos":{"anterior":1,"financeiro":1,"conversao":1}}')
      OR (SELECT valor FROM public.atendimentos WHERE agendamento_id = plano_atual) IS DISTINCT FROM 195
      OR public.valor_base_ciclo_agrominas(pet, 1) IS DISTINCT FROM 195
      OR EXISTS (SELECT 1 FROM public.agendamentos WHERE id IN (plano_antigo, parcial, convertido) AND valor_total <> 180)
      OR (SELECT valor_total FROM public.agendamentos WHERE id = outra_frequencia) IS DISTINCT FROM 80
      OR (SELECT valor FROM public.pagamentos_planos p WHERE p.pet_id = pet AND p.ciclo = 2) IS DISTINCT FROM 60 THEN
      RAISE EXCEPTION 'Ciclo de % inconsistente: %', frequencia_teste, resposta;
    END IF;
    PERFORM public.registrar_pagamento_plano_agrominas(pet, 1, 195, 'Pix', hoje);
  END LOOP;
END
$$;

ROLLBACK;
