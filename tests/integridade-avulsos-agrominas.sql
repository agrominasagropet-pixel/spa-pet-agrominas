-- Banco local de teste com as migrações aplicadas.
BEGIN;
DO $$
DECLARE
  admin uuid := gen_random_uuid();
  operador uuid := gen_random_uuid();
  pet uuid := gen_random_uuid();
  agenda uuid := gen_random_uuid();
  atendimento uuid := gen_random_uuid();
  id_plano uuid := gen_random_uuid();
  hoje date := (statement_timestamp() AT TIME ZONE 'America/Sao_Paulo')::date;
BEGIN
  INSERT INTO public.perfis(id,perfil) VALUES (admin,'admin'), (operador,'operacional');
  INSERT INTO public.pets(id,cliente_id,nome,frequencia,valor_total)
    VALUES (pet,gen_random_uuid(),'Teste','Avulso',100);
  PERFORM set_config('request.jwt.claim.sub', admin::text, true);
  INSERT INTO public.agendamentos(id,pet_id,data,plano,status,pagamento_status,valor_total)
    VALUES (agenda,pet,hoje,'Avulso','Concluído','Pendente',100);
  INSERT INTO public.atendimentos(id,agendamento_id,pet_id,data,valor)
    VALUES (atendimento,agenda,pet,hoje,100);

  PERFORM set_config('request.jwt.claim.sub', operador::text, true);
  BEGIN
    PERFORM public.registrar_pagamento_avulso_agrominas(atendimento,100,'Pix',hoje);
    RAISE EXCEPTION 'Operador conseguiu receber.';
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM <> 'Somente a administração pode registrar pagamentos.' THEN RAISE; END IF;
  END;

  PERFORM set_config('request.jwt.claim.sub', admin::text, true);
  PERFORM public.corrigir_valor_avulso_agrominas(agenda,125.50);
  BEGIN
    PERFORM public.registrar_pagamento_avulso_agrominas(atendimento,100,'Pix',hoje);
    RAISE EXCEPTION 'Recebimento com preço desatualizado aceito.';
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM NOT LIKE 'A cobrança mudou,%' THEN RAISE; END IF;
  END;
  PERFORM public.registrar_pagamento_avulso_agrominas(atendimento,125.50,'Pix',hoje);
  BEGIN
    PERFORM public.registrar_pagamento_avulso_agrominas(atendimento,125.50,'Pix',hoje);
    RAISE EXCEPTION 'Segunda quitação aceita.';
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM NOT LIKE 'O atendimento mudou%' THEN RAISE; END IF;
  END;
  BEGIN
    PERFORM public.corrigir_valor_avulso_agrominas(agenda,130);
    RAISE EXCEPTION 'A correção alterou o preço de um avulso quitado.';
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM <> 'A correção deve respeitar o valor já recebido.' THEN RAISE; END IF;
  END;
  PERFORM public.desfazer_pagamento_agrominas('avulso',atendimento,'Teste local de estorno');
  IF (SELECT valor_total FROM public.agendamentos WHERE id = agenda) IS DISTINCT FROM 125.50
    OR NOT EXISTS (SELECT 1 FROM public.atendimentos WHERE id = atendimento AND valor = 125.50
      AND forma_pagamento IS NULL AND data_pagamento IS NULL)
    OR NOT EXISTS (SELECT 1 FROM public.estornos_pagamentos_agrominas
      WHERE registro_original_id = atendimento AND valor = 125.50) THEN
    RAISE EXCEPTION 'O valor original ou o histórico do estorno foi perdido.';
  END IF;

  INSERT INTO public.conversoes_avulso_plano(pet_id,agendamento_avulso_id,atendimento_original_id,ciclo,
    plano_destino,valor_plano,credito_avulso) VALUES (pet,agenda,atendimento,1,'Quinzenal',150,0);
  BEGIN
    PERFORM public.registrar_pagamento_avulso_agrominas(atendimento,125.50,'Pix',hoje);
    RAISE EXCEPTION 'Recebimento avulso aceito depois da conversão.';
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM NOT LIKE 'O atendimento mudou%' THEN RAISE; END IF;
  END;

  INSERT INTO public.agendamentos(id,pet_id,ciclo,data,plano,status,pagamento_status,valor_total)
    VALUES (id_plano,pet,2,hoje,'Mensal','Concluído','Pendente',160);
  PERFORM public.alterar_cobranca_plano_sem_recebimento_agrominas(pet,2,'cancelar');
  IF (SELECT pagamento_status FROM public.agendamentos WHERE id = id_plano) <> 'Cancelado' THEN
    RAISE EXCEPTION 'O cancelamento da cobrança não preservou o atendimento.';
  END IF;
  BEGIN
    PERFORM public.registrar_pagamento_plano_agrominas(pet,2,160,'Pix',hoje);
    RAISE EXCEPTION 'Aceitou receber uma cobrança cancelada.';
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM NOT LIKE 'Ciclo com cobranca cancelada:%' THEN RAISE; END IF;
  END;
  PERFORM public.alterar_cobranca_plano_sem_recebimento_agrominas(pet,2,'reabrir');
  PERFORM public.registrar_pagamento_plano_agrominas(pet,2,160,'Pix',hoje);
  BEGIN
    PERFORM public.alterar_cobranca_plano_sem_recebimento_agrominas(pet,2,'cancelar');
    RAISE EXCEPTION 'Aceitou cancelar depois de receber.';
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM <> 'Este ciclo já possui recebimento registrado.' THEN RAISE; END IF;
  END;
  IF (SELECT status FROM public.agendamentos WHERE id = id_plano) <> 'Concluído' THEN
    RAISE EXCEPTION 'A alteração financeira mudou o comparecimento.';
  END IF;
END
$$;
ROLLBACK;
