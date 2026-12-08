BEGIN;

CREATE FUNCTION public.registrar_pagamento_avulso_agrominas(
  p_atendimento_id uuid, p_valor numeric, p_forma text, p_data date
)
RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  pet uuid;
  pet_atendimento uuid;
  agendamento uuid;
  banho public.agendamentos%ROWTYPE;
  atendimento public.atendimentos%ROWTYPE;
BEGIN
  IF NOT public.usuario_e_admin() THEN
    RAISE EXCEPTION 'Somente a administração pode registrar pagamentos.';
  END IF;
  IF p_valor IS NULL OR p_valor <= 0 OR p_valor <> round(p_valor, 2)
    OR p_valor IN ('NaN'::numeric, 'Infinity'::numeric)
    OR p_forma IS NULL OR p_forma NOT IN ('Pix','Dinheiro','Débito','Crédito','Outro')
    OR p_data IS NULL OR p_data > (statement_timestamp() AT TIME ZONE 'America/Sao_Paulo')::date THEN
    RAISE EXCEPTION 'Dados de pagamento inválidos.';
  END IF;

  SELECT coalesce(a.pet_id, t.pet_id), t.pet_id, t.agendamento_id
    INTO pet, pet_atendimento, agendamento
    FROM public.atendimentos t LEFT JOIN public.agendamentos a ON a.id = t.agendamento_id
    WHERE t.id = p_atendimento_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'Atendimento não encontrado.'; END IF;

  -- Mesma ordem de bloqueios do reajuste e da conversão.
  PERFORM 1 FROM public.pets WHERE id = pet FOR UPDATE;
  IF agendamento IS NOT NULL THEN
    SELECT * INTO banho FROM public.agendamentos WHERE id = agendamento FOR UPDATE;
    IF NOT FOUND OR banho.pet_id IS DISTINCT FROM pet
      OR (pet_atendimento IS NOT NULL AND pet_atendimento <> pet)
      OR lower(btrim(coalesce(banho.plano, 'Avulso'))) <> 'avulso'
      OR lower(btrim(coalesce(banho.status, ''))) IN ('cancelado', 'cancelada')
      OR lower(btrim(coalesce(banho.pagamento_status, ''))) IN ('pago', 'cancelado', 'cancelada')
      OR banho.valor_total IS DISTINCT FROM p_valor THEN
      RAISE EXCEPTION 'A cobrança mudou, foi convertida ou cancelada. Atualize e confira antes de receber.';
    END IF;
  END IF;

  SELECT * INTO atendimento FROM public.atendimentos WHERE id = p_atendimento_id FOR UPDATE;
  IF NOT FOUND OR atendimento.pet_id IS DISTINCT FROM pet_atendimento
    OR atendimento.agendamento_id IS DISTINCT FROM agendamento
    OR atendimento.forma_pagamento IS NOT NULL OR atendimento.data_pagamento IS NOT NULL
    OR atendimento.valor IS DISTINCT FROM p_valor
    OR EXISTS (SELECT 1 FROM public.conversoes_avulso_plano c
      WHERE c.atendimento_original_id = p_atendimento_id OR c.agendamento_avulso_id = agendamento)
    OR EXISTS (SELECT 1 FROM public.atendimentos t
      WHERE t.agendamento_id = agendamento AND t.id <> p_atendimento_id) THEN
    RAISE EXCEPTION 'O atendimento mudou ou precisa de conferência. Atualize antes de receber.';
  END IF;

  UPDATE public.atendimentos SET forma_pagamento = p_forma, data_pagamento = p_data
    WHERE id = p_atendimento_id;
  RETURN p_atendimento_id;
END
$$;

CREATE FUNCTION public.corrigir_valor_avulso_agrominas(p_agendamento_id uuid, p_valor numeric)
RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  pet uuid;
  banho public.agendamentos%ROWTYPE;
  atendimento public.atendimentos%ROWTYPE;
  quantidade integer;
BEGIN
  IF NOT public.usuario_e_admin() THEN RAISE EXCEPTION 'Permissão administrativa necessária.'; END IF;
  IF p_valor IS NULL OR p_valor < 0 OR p_valor <> round(p_valor, 2)
    OR p_valor IN ('NaN'::numeric, 'Infinity'::numeric) THEN
    RAISE EXCEPTION 'Informe um valor válido com até duas casas decimais.';
  END IF;

  SELECT pet_id INTO pet FROM public.agendamentos WHERE id = p_agendamento_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'Agendamento não encontrado.'; END IF;
  PERFORM 1 FROM public.pets WHERE id = pet FOR UPDATE;
  SELECT * INTO banho FROM public.agendamentos WHERE id = p_agendamento_id FOR UPDATE;
  IF NOT FOUND OR banho.pet_id IS DISTINCT FROM pet
    OR lower(btrim(coalesce(banho.plano, 'Avulso'))) <> 'avulso'
    OR lower(btrim(coalesce(banho.status, ''))) IN ('cancelado', 'cancelada')
    OR lower(btrim(coalesce(banho.pagamento_status, ''))) IN ('cancelado', 'cancelada') THEN
    RAISE EXCEPTION 'Agendamento alterado, cancelado ou convertido. Atualize a Agenda.';
  END IF;

  PERFORM 1 FROM public.atendimentos WHERE agendamento_id = p_agendamento_id ORDER BY id FOR UPDATE;
  SELECT count(*) INTO quantidade FROM public.atendimentos WHERE agendamento_id = p_agendamento_id;
  SELECT * INTO atendimento FROM public.atendimentos WHERE agendamento_id = p_agendamento_id LIMIT 1;
  IF quantidade > 1 OR (atendimento.pet_id IS NOT NULL AND atendimento.pet_id <> pet)
    OR EXISTS (SELECT 1 FROM public.conversoes_avulso_plano c
    WHERE c.agendamento_avulso_id = p_agendamento_id OR c.atendimento_original_id = atendimento.id) THEN
    RAISE EXCEPTION 'A cobrança precisa de conferência antes da correção.';
  END IF;

  IF atendimento.forma_pagamento IS NOT NULL OR atendimento.data_pagamento IS NOT NULL THEN
    IF atendimento.valor IS DISTINCT FROM p_valor THEN
      RAISE EXCEPTION 'A correção deve respeitar o valor já recebido.';
    END IF;
  ELSIF lower(btrim(coalesce(banho.pagamento_status, ''))) = 'pago' OR banho.forma_pagamento_plano IS NOT NULL THEN
    RAISE EXCEPTION 'Confira o recebimento antes de alterar o valor.';
  ELSIF atendimento.id IS NOT NULL THEN
    UPDATE public.atendimentos SET valor = p_valor
      WHERE id = atendimento.id AND valor IS DISTINCT FROM p_valor;
  END IF;

  UPDATE public.agendamentos SET valor_total = p_valor
    WHERE id = p_agendamento_id AND valor_total IS DISTINCT FROM p_valor;

  IF banho.valor_total IS DISTINCT FROM p_valor
    OR (atendimento.id IS NOT NULL AND atendimento.valor IS DISTINCT FROM p_valor) THEN
    INSERT INTO public.reajustes_agendamentos_agrominas (
      pet_id, autor, frequencia, valor_cadastro_anterior, valor_novo, confirmacao_explicita, alteracoes
    ) VALUES (pet, auth.uid(), 'avulso', NULL, p_valor, true,
      jsonb_build_array(jsonb_build_object(
        'origem', 'correcao', 'agendamento_id', banho.id, 'valor_agendamento_anterior', banho.valor_total,
        'atendimento_id', atendimento.id, 'valor_atendimento_anterior', atendimento.valor
      )));
  END IF;
END
$$;

CREATE FUNCTION public.alterar_cobranca_plano_sem_recebimento_agrominas(
  p_pet uuid, p_ciclo integer, p_acao text
)
RETURNS integer
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  quantidade integer;
  novo_status text;
BEGIN
  IF NOT public.usuario_e_admin() THEN RAISE EXCEPTION 'Permissão administrativa necessária.'; END IF;
  IF p_pet IS NULL OR p_ciclo IS NULL OR p_ciclo < 1 OR p_acao IS NULL
    OR p_acao NOT IN ('cancelar', 'reabrir') THEN
    RAISE EXCEPTION 'Ciclo ou ação inválida.';
  END IF;

  PERFORM 1 FROM public.pets WHERE id = p_pet FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Pet não encontrado.'; END IF;
  PERFORM 1 FROM public.agendamentos WHERE pet_id = p_pet AND ciclo = p_ciclo
    AND lower(btrim(coalesce(plano, 'Avulso'))) <> 'avulso' ORDER BY id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Ciclo não encontrado.'; END IF;

  IF EXISTS (SELECT 1 FROM public.conversoes_avulso_plano WHERE pet_id = p_pet AND ciclo = p_ciclo) THEN
    RAISE EXCEPTION 'Este ciclo foi convertido. Confira o saldo da conversão.';
  END IF;
  IF EXISTS (SELECT 1 FROM public.pagamentos_planos WHERE pet_id = p_pet AND ciclo = p_ciclo)
    OR EXISTS (
      SELECT 1 FROM public.atendimentos t JOIN public.agendamentos a ON a.id = t.agendamento_id
      WHERE a.pet_id = p_pet AND a.ciclo = p_ciclo
        AND lower(btrim(coalesce(a.plano, 'Avulso'))) <> 'avulso'
        AND (nullif(btrim(t.forma_pagamento), '') IS NOT NULL OR t.data_pagamento IS NOT NULL)
    ) THEN
    RAISE EXCEPTION 'Este ciclo já possui recebimento registrado.';
  END IF;
  IF p_acao = 'cancelar' AND EXISTS (
    SELECT 1 FROM public.agendamentos WHERE pet_id = p_pet AND ciclo = p_ciclo
      AND lower(btrim(coalesce(plano, 'Avulso'))) <> 'avulso'
      AND lower(btrim(coalesce(pagamento_status, ''))) = 'pago'
  ) THEN
    RAISE EXCEPTION 'O ciclo está marcado como pago. Confira antes de cancelar.';
  END IF;

  novo_status := CASE p_acao WHEN 'cancelar' THEN 'Cancelado' ELSE 'Pendente' END;
  UPDATE public.agendamentos
  SET pagamento_status = novo_status,
      forma_pagamento_plano = CASE WHEN p_acao = 'reabrir' THEN NULL ELSE forma_pagamento_plano END
  WHERE pet_id = p_pet AND ciclo = p_ciclo
    AND lower(btrim(coalesce(plano, 'Avulso'))) <> 'avulso'
    AND (pagamento_status IS DISTINCT FROM novo_status
      OR (p_acao = 'reabrir' AND forma_pagamento_plano IS NOT NULL));
  GET DIAGNOSTICS quantidade = ROW_COUNT;
  RETURN quantidade;
END
$$;

REVOKE ALL ON FUNCTION public.registrar_pagamento_avulso_agrominas(uuid, numeric, text, date),
  public.alterar_cobranca_plano_sem_recebimento_agrominas(uuid, integer, text),
  public.corrigir_valor_avulso_agrominas(uuid, numeric) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.registrar_pagamento_avulso_agrominas(uuid, numeric, text, date),
  public.alterar_cobranca_plano_sem_recebimento_agrominas(uuid, integer, text),
  public.corrigir_valor_avulso_agrominas(uuid, numeric) TO authenticated;

COMMIT;
