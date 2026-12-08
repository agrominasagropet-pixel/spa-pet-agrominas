-- Executar no banco descartável de testes, com a migração aplicada.
BEGIN;

DO $$
DECLARE
  administrador uuid := gen_random_uuid();
  pet uuid := gen_random_uuid();
  cliente uuid := gen_random_uuid();
  hoje date := (statement_timestamp() AT TIME ZONE 'America/Sao_Paulo')::date;
  banho_pago uuid := gen_random_uuid();
  banho_parcial uuid := gen_random_uuid();
  proposta numeric;
  valor_atual numeric := 180;
  faixa record;
BEGIN
  INSERT INTO public.perfis(id, perfil) VALUES (administrador, 'admin');
  PERFORM set_config('request.jwt.claim.sub', administrador::text, true);
  INSERT INTO public.pets(id, cliente_id, nome, frequencia, valor_total)
  VALUES (pet, cliente, 'Pet de teste', 'Mensal', valor_atual);

  INSERT INTO public.agendamentos(id, pet_id, ciclo, data, plano, status, pagamento_status, valor_total)
  VALUES
    (banho_pago, pet, 1, hoje, 'Mensal', 'Agendado', 'Pago', 180),
    (banho_parcial, pet, 2, hoje, 'Mensal', 'Agendado', 'Pendente', 180),
    (gen_random_uuid(), pet, 3, hoje, 'Mensal', 'Agendado', 'Pendente', 180),
    (gen_random_uuid(), pet, 4, hoje, 'Quinzenal', 'Agendado', 'Pendente', 100),
    (gen_random_uuid(), pet, NULL, hoje, 'Avulso', 'Agendado', 'Pendente', 55),
    (gen_random_uuid(), pet, 5, hoje, 'Mensal', 'Agendado', 'Pendente', 180),
    (gen_random_uuid(), pet, 5, hoje, 'Quinzenal', 'Agendado', 'Pendente', 100);

  INSERT INTO public.pagamentos_planos(pet_id, ciclo, valor, forma_pagamento, data_pagamento)
  VALUES (pet, 1, 180, 'Pix', hoje), (pet, 2, 70, 'Pix', hoje);

  FOREACH proposta IN ARRAY ARRAY[160, 200] LOOP
    BEGIN
      PERFORM public.corrigir_valor_ciclo_agrominas(banho_pago, proposta);
      RAISE EXCEPTION 'Uma correção indevida no ciclo quitado foi aceita.';
    EXCEPTION WHEN raise_exception THEN
      IF SQLERRM <> 'A correção deve respeitar os recebimentos existentes no ciclo.' THEN RAISE; END IF;
    END;
  END LOOP;
  BEGIN
    PERFORM public.corrigir_valor_ciclo_agrominas(banho_parcial, 65);
    RAISE EXCEPTION 'Uma correção abaixo do total recebido foi aceita.';
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM <> 'A correção deve respeitar os recebimentos existentes no ciclo.' THEN RAISE; END IF;
  END;

  IF EXISTS (SELECT 1 FROM public.reajustes_valor_ciclo WHERE pet_id = pet) THEN
    RAISE EXCEPTION 'Uma correção recusada deixou registros de auditoria.';
  END IF;

  -- A quitação registrada permite sanar a divergência do valor dos banhos.
  UPDATE public.agendamentos SET valor_total = 170 WHERE id = banho_pago;
  INSERT INTO public.agendamentos(pet_id, ciclo, data, plano, status, pagamento_status, valor_total)
  VALUES (pet, 1, hoje + 7, 'Mensal', 'Agendado', 'Pago', 175);
  PERFORM public.corrigir_valor_ciclo_agrominas(banho_pago, 180);
  PERFORM public.corrigir_valor_ciclo_agrominas(banho_parcial, 140);
  IF public.valor_base_ciclo_agrominas(pet, 1) IS DISTINCT FROM 180
     OR public.valor_base_ciclo_agrominas(pet, 2) IS DISTINCT FROM 140
     OR (SELECT sum(valor) FROM public.pagamentos_planos WHERE pet_id = pet) IS DISTINCT FROM 250 THEN
    RAISE EXCEPTION 'Uma correção legítima falhou ou modificou recebimentos.';
  END IF;

  FOR faixa IN
    SELECT * FROM (VALUES
      ('Mensal', 200, 200, 100, 55),
      ('Quinzenal', 110, 200, 110, 55),
      ('Avulso', 60, 200, 110, 60)
    ) AS f(frequencia, novo, mensal, quinzenal, avulso)
  LOOP
    PERFORM public.salvar_reajuste_pet_agrominas(pet, valor_atual, jsonb_build_object(
      'cliente_id', cliente, 'nome', 'Pet de teste', 'frequencia', faixa.frequencia, 'valor_total', faixa.novo
    ));
    valor_atual := faixa.novo;

    IF (SELECT valor_total FROM public.agendamentos WHERE pet_id = pet AND ciclo = 3) IS DISTINCT FROM faixa.mensal
       OR (SELECT valor_total FROM public.agendamentos WHERE pet_id = pet AND ciclo = 4) IS DISTINCT FROM faixa.quinzenal
       OR (SELECT valor_total FROM public.agendamentos WHERE pet_id = pet AND plano = 'Avulso') IS DISTINCT FROM faixa.avulso
       OR EXISTS (SELECT 1 FROM public.agendamentos WHERE pet_id = pet AND ciclo = 5
         AND valor_total IS DISTINCT FROM CASE WHEN plano = 'Mensal' THEN 180 ELSE 100 END) THEN
      RAISE EXCEPTION 'O reajuste de % atingiu uma frequência incorreta.', faixa.frequencia;
    END IF;
  END LOOP;
END
$$;

ROLLBACK;
