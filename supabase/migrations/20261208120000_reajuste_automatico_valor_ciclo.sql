BEGIN;

CREATE TABLE public.reajustes_valor_ciclo (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  pet_id uuid NOT NULL,
  ciclo integer NOT NULL,
  valor_anterior numeric,
  valor_novo numeric NOT NULL CHECK (valor_novo >= 0),
  banhos_antes jsonb NOT NULL,
  banhos_depois jsonb NOT NULL,
  origem text NOT NULL CHECK (origem IN ('cadastro', 'correcao')),
  autor uuid NOT NULL,
  registrado_em timestamptz NOT NULL DEFAULT clock_timestamp()
);

CREATE INDEX reajustes_valor_ciclo_busca_idx
  ON public.reajustes_valor_ciclo (pet_id, ciclo, id DESC);

ALTER TABLE public.reajustes_valor_ciclo ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.reajustes_valor_ciclo FROM PUBLIC, anon, authenticated, service_role;
GRANT SELECT ON public.reajustes_valor_ciclo TO authenticated;
CREATE POLICY reajustes_valor_ciclo_admin ON public.reajustes_valor_ciclo
  FOR SELECT TO authenticated
  USING (EXISTS (SELECT 1 FROM public.perfis WHERE id = auth.uid() AND perfil = 'admin'));

-- Campo calculado do PostgREST. O valor esperado é específico de cada banho.
CREATE FUNCTION public.reajuste_ciclo(banho public.agendamentos)
RETURNS jsonb
LANGUAGE sql STABLE SECURITY INVOKER SET search_path = ''
AS $$
  SELECT jsonb_build_object(
    'valor_ciclo', r.valor_novo,
    'valor_banho', r.banhos_depois -> (banho.id::text)
  )
  FROM public.reajustes_valor_ciclo r
  WHERE r.pet_id = banho.pet_id AND r.ciclo = banho.ciclo
    AND lower(btrim(coalesce(banho.plano, 'avulso'))) <> 'avulso'
  ORDER BY r.id DESC LIMIT 1
$$;

CREATE FUNCTION public.valor_base_ciclo_agrominas(p_pet uuid, p_ciclo integer)
RETURNS numeric
LANGUAGE sql STABLE SECURITY INVOKER SET search_path = ''
AS $$
  WITH reajuste AS (
    SELECT valor_novo, banhos_depois
    FROM public.reajustes_valor_ciclo
    WHERE pet_id = p_pet AND ciclo = p_ciclo
    ORDER BY id DESC LIMIT 1
  )
  SELECT CASE
    WHEN count(*) = 0 THEN NULL
    WHEN EXISTS (SELECT 1 FROM reajuste) THEN
      CASE WHEN bool_and(
        a.valor_total IS NOT NULL
        AND (r.banhos_depois ->> a.id::text)::numeric IS NOT DISTINCT FROM a.valor_total
      ) THEN (SELECT valor_novo FROM reajuste) END
    WHEN count(a.valor_total) = count(*) AND count(DISTINCT a.valor_total) = 1
      AND min(a.valor_total) >= 0 THEN min(a.valor_total)
  END
  FROM public.agendamentos a
  LEFT JOIN reajuste r ON true
  WHERE a.pet_id = p_pet AND a.ciclo = p_ciclo AND lower(btrim(coalesce(a.plano, 'avulso'))) <> 'avulso'
$$;

CREATE FUNCTION public.aplicar_valor_ciclo_agrominas(
  p_pet uuid, p_ciclo integer, p_valor numeric, p_origem text, p_frequencia text DEFAULT NULL
)
RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  hoje date := (statement_timestamp() AT TIME ZONE 'America/Sao_Paulo')::date;
  valor_anterior numeric;
  antes jsonb;
  depois jsonb;
  elegiveis bigint;
  qtd_recebimentos bigint;
  recebido numeric;
  recebimento_invalido boolean;
BEGIN
  IF NOT public.usuario_e_admin() THEN
    RAISE EXCEPTION 'Permissão administrativa necessária.';
  END IF;
  IF p_valor IS NULL OR p_valor = 'NaN'::numeric OR p_valor < 0
    OR p_valor <> round(p_valor, 2) OR p_valor = 'Infinity'::numeric THEN
    RAISE EXCEPTION 'Informe um valor válido com até duas casas decimais.';
  END IF;

  PERFORM 1 FROM public.pets WHERE id = p_pet FOR UPDATE;
  PERFORM 1 FROM public.agendamentos
    WHERE pet_id = p_pet AND ciclo = p_ciclo AND lower(btrim(coalesce(plano, 'avulso'))) <> 'avulso'
    ORDER BY id FOR UPDATE;

  -- A cobrança é única por pet/ciclo. Um ciclo com frequências misturadas
  -- precisa de conferência antes que possa receber um reajuste de cadastro.
  IF p_origem = 'cadastro' AND (
    p_frequencia IS NULL OR EXISTS (
      SELECT 1 FROM public.agendamentos a
      WHERE a.pet_id = p_pet AND a.ciclo = p_ciclo
        AND lower(btrim(coalesce(a.plano, 'avulso'))) <> 'avulso'
        AND lower(btrim(a.plano)) <> p_frequencia
    )
  ) THEN
    RETURN;
  END IF;

  IF EXISTS (
    SELECT 1 FROM public.conversoes_avulso_plano WHERE pet_id = p_pet AND ciclo = p_ciclo
  ) THEN
    IF p_origem = 'correcao' THEN
      RAISE EXCEPTION 'Este ciclo foi convertido. Confira o valor em Pagamentos.';
    END IF;
    RETURN;
  END IF;

  IF p_origem = 'cadastro' AND (
    EXISTS (SELECT 1 FROM public.pagamentos_planos WHERE pet_id = p_pet AND ciclo = p_ciclo)
    OR EXISTS (
      SELECT 1 FROM public.agendamentos a
      LEFT JOIN public.atendimentos t ON t.agendamento_id = a.id
      WHERE a.pet_id = p_pet AND a.ciclo = p_ciclo AND lower(btrim(coalesce(a.plano, 'avulso'))) <> 'avulso'
        AND (
          lower(btrim(coalesce(a.pagamento_status, ''))) <> 'pendente'
          OR nullif(btrim(a.forma_pagamento_plano), '') IS NOT NULL
          OR nullif(btrim(t.forma_pagamento), '') IS NOT NULL
          OR t.data_pagamento IS NOT NULL
        )
    )
  ) THEN
    RETURN;
  END IF;

  SELECT jsonb_object_agg(a.id, a.valor_total),
    jsonb_object_agg(a.id, CASE WHEN a.elegivel THEN p_valor ELSE a.valor_total END),
    count(*) FILTER (WHERE a.elegivel)
  INTO antes, depois, elegiveis
  FROM (
    SELECT a.id, a.valor_total,
      CASE WHEN p_origem = 'correcao' THEN
        lower(btrim(coalesce(a.status, ''))) NOT IN ('cancelado', 'cancelada')
      ELSE a.data >= hoje
        AND lower(btrim(coalesce(a.status, ''))) IN ('agendado', 'pendente', 'confirmado', 'confirmada')
        AND NOT EXISTS (SELECT 1 FROM public.atendimentos t WHERE t.agendamento_id = a.id)
      END AS elegivel
    FROM public.agendamentos a
    WHERE a.pet_id = p_pet AND a.ciclo = p_ciclo AND lower(btrim(coalesce(a.plano, 'avulso'))) <> 'avulso'
  ) a;

  IF elegiveis = 0 THEN RETURN; END IF;
  valor_anterior := public.valor_base_ciclo_agrominas(p_pet, p_ciclo);
  IF p_origem = 'cadastro' AND valor_anterior IS NULL THEN
    RAISE EXCEPTION 'Valores divergentes no ciclo %. Use Corrigir valor antes de reajustar.', p_ciclo;
  END IF;
  IF antes = depois AND valor_anterior IS NOT DISTINCT FROM p_valor THEN RETURN; END IF;

  IF p_origem = 'correcao' THEN
    SELECT count(*), sum(round(pg.valor, 2)), bool_or(
      pg.valor IS NULL OR pg.valor < 0 OR pg.valor IN ('NaN'::numeric, 'Infinity'::numeric)
    )
    INTO qtd_recebimentos, recebido, recebimento_invalido
    FROM public.pagamentos_planos pg
    WHERE pg.pet_id = p_pet AND pg.ciclo = p_ciclo;

    -- A correção pode sanar uma divergência pelo valor recebido. Para um
    -- ciclo comprovadamente parcial, pode corrigir o saldo sem gerar excesso.
    IF qtd_recebimentos > 0 AND (
      recebimento_invalido
      OR p_valor < recebido
      OR ((valor_anterior IS NULL OR recebido >= valor_anterior) AND p_valor <> recebido)
      OR EXISTS (SELECT 1 FROM jsonb_each_text(depois) b WHERE b.value IS NULL)
    ) THEN
      RAISE EXCEPTION 'A correção deve respeitar os recebimentos existentes no ciclo.';
    END IF;
  END IF;

  UPDATE public.agendamentos a
  SET valor_total = alterado.value::numeric
  FROM jsonb_each_text(depois) AS alterado
  WHERE a.id = alterado.key::uuid AND a.valor_total IS DISTINCT FROM alterado.value::numeric;

  INSERT INTO public.reajustes_valor_ciclo (
    pet_id, ciclo, valor_anterior, valor_novo, banhos_antes, banhos_depois, origem, autor
  ) VALUES (p_pet, p_ciclo, valor_anterior, p_valor, antes, depois, p_origem, auth.uid());
END
$$;

CREATE FUNCTION public.sincronizar_valor_pet_agrominas(p_pet uuid, p_valor numeric)
RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  hoje date := (statement_timestamp() AT TIME ZONE 'America/Sao_Paulo')::date;
  ciclo_alvo integer;
  frequencia_alvo text;
BEGIN
  IF NOT public.usuario_e_admin() THEN
    RAISE EXCEPTION 'Permissão administrativa necessária.';
  END IF;
  IF p_valor IS NULL OR p_valor = 'NaN'::numeric OR p_valor < 0
    OR p_valor <> round(p_valor, 2) OR p_valor = 'Infinity'::numeric THEN
    RAISE EXCEPTION 'Informe um valor válido com até duas casas decimais.';
  END IF;

  SELECT lower(btrim(p.frequencia)) INTO frequencia_alvo
  FROM public.pets p WHERE p.id = p_pet;

  IF frequencia_alvo IN ('mensal', 'quinzenal') THEN
    FOR ciclo_alvo IN
      SELECT DISTINCT a.ciclo FROM public.agendamentos a
      WHERE a.pet_id = p_pet AND a.ciclo IS NOT NULL AND lower(btrim(a.plano)) = frequencia_alvo
        AND a.data >= hoje AND lower(btrim(coalesce(a.status, ''))) IN ('agendado', 'pendente', 'confirmado', 'confirmada')
      ORDER BY a.ciclo
    LOOP
      PERFORM public.aplicar_valor_ciclo_agrominas(p_pet, ciclo_alvo, p_valor, 'cadastro', frequencia_alvo);
    END LOOP;
  END IF;

  IF frequencia_alvo IS DISTINCT FROM 'avulso' THEN RETURN; END IF;

  PERFORM 1 FROM public.agendamentos a
  WHERE a.pet_id = p_pet AND lower(btrim(coalesce(a.plano, 'avulso'))) = 'avulso'
    AND a.data >= hoje AND lower(btrim(coalesce(a.status, ''))) IN ('agendado', 'pendente', 'confirmado', 'confirmada')
  ORDER BY a.id FOR UPDATE;

  UPDATE public.agendamentos a SET valor_total = p_valor
  WHERE a.pet_id = p_pet AND lower(btrim(coalesce(a.plano, 'avulso'))) = 'avulso'
    AND a.data >= hoje AND lower(btrim(coalesce(a.status, ''))) IN ('agendado', 'pendente', 'confirmado', 'confirmada')
    AND lower(btrim(coalesce(a.pagamento_status, ''))) = 'pendente'
    AND nullif(btrim(a.forma_pagamento_plano), '') IS NULL
    AND a.valor_total IS DISTINCT FROM p_valor
    AND NOT EXISTS (SELECT 1 FROM public.atendimentos t WHERE t.agendamento_id = a.id);

END
$$;

-- Entrada exclusiva do Cadastro para alteração de preço. Renovação e conversão
-- continuam salvando seus próprios dados pelos RPCs existentes.
CREATE FUNCTION public.salvar_reajuste_pet_agrominas(
  p_pet uuid, p_valor_anterior numeric, p_dados jsonb
)
RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  dados public.pets%ROWTYPE;
  valor_informado numeric;
  atual numeric;
BEGIN
  IF NOT public.usuario_e_admin() THEN
    RAISE EXCEPTION 'Permissão administrativa necessária.';
  END IF;
  valor_informado := (p_dados->>'valor_total')::numeric;
  IF valor_informado IS NULL OR valor_informado IN ('NaN'::numeric, 'Infinity'::numeric)
    OR valor_informado < 0 OR valor_informado <> round(valor_informado, 2) THEN
    RAISE EXCEPTION 'Informe um valor válido com até duas casas decimais.';
  END IF;
  dados := jsonb_populate_record(NULL::public.pets, p_dados);

  SELECT valor_total INTO atual FROM public.pets
  WHERE id = p_pet AND cliente_id = dados.cliente_id FOR UPDATE;
  IF NOT FOUND OR atual IS DISTINCT FROM p_valor_anterior THEN
    RAISE EXCEPTION 'O cadastro do pet mudou. Reabra a edição e tente novamente.';
  END IF;

  UPDATE public.pets
  SET nome = dados.nome, "raça" = dados."raça", sexo = dados.sexo,
      data_nascimento = dados.data_nascimento, peso = dados.peso,
      observacoes = dados.observacoes, banho_tosa = dados.banho_tosa,
      tosas = dados.tosas, adicionais = dados.adicionais,
      frequencia = dados.frequencia, data_inicio = dados.data_inicio,
      turno = dados.turno, valor_total = dados.valor_total
  WHERE id = p_pet;

  IF atual IS DISTINCT FROM dados.valor_total THEN
    PERFORM public.sincronizar_valor_pet_agrominas(p_pet, dados.valor_total);
  END IF;
END
$$;

CREATE FUNCTION public.corrigir_valor_ciclo_agrominas(p_agendamento_id uuid, p_valor numeric)
RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  alvo public.agendamentos%ROWTYPE;
BEGIN
  IF NOT public.usuario_e_admin() THEN
    RAISE EXCEPTION 'Permissão administrativa necessária.';
  END IF;

  SELECT * INTO alvo FROM public.agendamentos WHERE id = p_agendamento_id;
  IF NOT FOUND OR alvo.ciclo IS NULL OR lower(btrim(coalesce(alvo.plano, 'avulso'))) = 'avulso' THEN
    RAISE EXCEPTION 'Ciclo não identificado.';
  END IF;

  PERFORM 1 FROM public.pets WHERE id = alvo.pet_id FOR UPDATE;
  PERFORM 1 FROM public.agendamentos
    WHERE id = alvo.id AND pet_id = alvo.pet_id AND ciclo = alvo.ciclo AND plano = alvo.plano
    FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'O agendamento mudou. Atualize a Agenda.'; END IF;

  PERFORM public.aplicar_valor_ciclo_agrominas(alvo.pet_id, alvo.ciclo, p_valor, 'correcao');
END
$$;

REVOKE ALL ON FUNCTION public.aplicar_valor_ciclo_agrominas(uuid, integer, numeric, text, text),
  public.sincronizar_valor_pet_agrominas(uuid, numeric)
  FROM PUBLIC, anon, authenticated, service_role;
REVOKE ALL ON FUNCTION public.reajuste_ciclo(public.agendamentos),
  public.valor_base_ciclo_agrominas(uuid, integer),
  public.salvar_reajuste_pet_agrominas(uuid, numeric, jsonb),
  public.corrigir_valor_ciclo_agrominas(uuid, numeric)
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.reajuste_ciclo(public.agendamentos),
  public.salvar_reajuste_pet_agrominas(uuid, numeric, jsonb),
  public.corrigir_valor_ciclo_agrominas(uuid, numeric) TO authenticated;


CREATE OR REPLACE FUNCTION public.registrar_pagamento_plano_agrominas(p_pet_id uuid, p_ciclo integer, p_valor numeric, p_forma text, p_data date, p_regularizacao boolean DEFAULT false)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
DECLARE
  v_id uuid;
  v_total integer;
  v_valor_autorizado numeric;
  v_pagos integer;
  v_cancelados integer;
  v_atualizados integer;
BEGIN
  IF auth.uid() IS NULL OR NOT public.usuario_e_admin() THEN
    RAISE EXCEPTION 'Acesso restrito ao administrador.';
  END IF;
  IF p_pet_id IS NULL OR p_ciclo IS NULL OR p_ciclo < 1
     OR p_valor IS NULL OR p_valor IN ('NaN'::numeric, 'Infinity'::numeric)
     OR p_valor < 0 OR p_valor <> round(p_valor, 2)
     OR p_forma IS NULL OR p_forma NOT IN ('Pix','Dinheiro','Débito','Crédito','Outro')
     OR p_data IS NULL
     OR p_data > (now() AT TIME ZONE 'America/Sao_Paulo')::date THEN
    RAISE EXCEPTION 'Dados de pagamento invalidos.';
  END IF;

  -- Serializa operacoes financeiras do mesmo pet.
  PERFORM 1 FROM public.pets WHERE id = p_pet_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Pet nao encontrado.'; END IF;

  -- Bloqueia todos os agendamentos do ciclo ate o fim da transacao.
  PERFORM 1 FROM public.agendamentos
  WHERE pet_id = p_pet_id AND ciclo = p_ciclo
  ORDER BY id FOR UPDATE;

  SELECT count(*),
         count(*) FILTER (WHERE lower(trim(coalesce(pagamento_status,''))) = 'pago'),
         count(*) FILTER (WHERE lower(trim(coalesce(pagamento_status,''))) IN ('cancelado', 'cancelada'))
  INTO v_total, v_pagos, v_cancelados
  FROM public.agendamentos
  WHERE pet_id = p_pet_id AND ciclo = p_ciclo
    AND lower(btrim(coalesce(plano, 'avulso'))) <> 'avulso';

  -- Ciclos originados de conversao tem fluxo financeiro proprio.
  -- Bloqueia inclusive a opcao de regularizacao para evitar duplicidade
  -- de creditos avulsos e recebimentos parciais.
  IF EXISTS (
    SELECT 1 FROM public.conversoes_avulso_plano c
    WHERE c.pet_id = p_pet_id AND c.ciclo = p_ciclo
  ) THEN
    RAISE EXCEPTION 'Ciclo de conversao: utilize o recebimento de saldo da conversao. Nao registre como pagamento integral.';
  END IF;

  IF v_total = 0 THEN RAISE EXCEPTION 'Ciclo de plano nao encontrado.'; END IF;
  IF v_cancelados > 0 THEN RAISE EXCEPTION 'Ciclo com cobranca cancelada: revisar antes de receber.'; END IF;
  IF v_pagos > 0 AND NOT coalesce(p_regularizacao, false) THEN
    RAISE EXCEPTION 'Ciclo ja marcado como pago. Confira antes de registrar.';
  END IF;
  IF EXISTS (SELECT 1 FROM public.pagamentos_planos WHERE pet_id=p_pet_id AND ciclo=p_ciclo) THEN
    RAISE EXCEPTION 'Ja existe recebimento registrado para este ciclo.';
  END IF;

  v_valor_autorizado := public.valor_base_ciclo_agrominas(p_pet_id, p_ciclo);
  IF v_valor_autorizado IS NULL THEN
    RAISE EXCEPTION 'Os valores do ciclo precisam de conferência antes do recebimento.';
  END IF;
  IF p_valor <> v_valor_autorizado THEN
    RAISE EXCEPTION 'O valor autorizado do ciclo é R$ %. Atualize a página.', v_valor_autorizado;
  END IF;

  INSERT INTO public.pagamentos_planos
    (pet_id,ciclo,valor,forma_pagamento,data_pagamento)
  VALUES (p_pet_id,p_ciclo,round(p_valor,2),p_forma,p_data)
  RETURNING id INTO v_id;

  UPDATE public.agendamentos
  SET pagamento_status='Pago', forma_pagamento_plano=p_forma
  WHERE pet_id=p_pet_id AND ciclo=p_ciclo
    AND lower(btrim(coalesce(plano, 'avulso'))) <> 'avulso';
  GET DIAGNOSTICS v_atualizados = ROW_COUNT;
  IF v_atualizados <> v_total THEN
    RAISE EXCEPTION 'Falha ao atualizar todos os banhos. Pagamento revertido.';
  END IF;
  RETURN v_id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.converter_avulso_em_plano_agrominas(p_agendamento_id uuid, p_plano text, p_valor_plano numeric, p_turno text DEFAULT NULL::text)
 RETURNS TABLE(conversao_id uuid, ciclo_criado integer, credito numeric, saldo numeric)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_ag public.agendamentos%ROWTYPE;
  v_pet public.pets%ROWTYPE;
  v_atendimento_id uuid;
  v_pet_id uuid;
  v_ciclo integer;
  v_qtd integer;
  v_intervalo integer;
  v_credito numeric;
  v_id uuid;
  v_i integer;
  v_turno text;
  v_horario time;
  v_primeira_data_futura date;
BEGIN
  IF auth.uid() IS NULL OR NOT public.usuario_e_admin() THEN
    RAISE EXCEPTION 'Acesso restrito ao administrador';
  END IF;

  IF p_plano IS NULL OR p_plano NOT IN ('Quinzenal', 'Mensal')
     OR p_valor_plano IS NULL OR p_valor_plano IN ('NaN'::numeric, 'Infinity'::numeric)
     OR p_valor_plano <= 0 OR p_valor_plano <> round(p_valor_plano, 2) THEN
    RAISE EXCEPTION 'Plano ou valor inválido';
  END IF;

  SELECT pet_id INTO v_pet_id FROM public.agendamentos WHERE id = p_agendamento_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'Agendamento não encontrado'; END IF;

  SELECT * INTO v_pet FROM public.pets WHERE id = v_pet_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Pet não encontrado'; END IF;

  SELECT * INTO v_ag FROM public.agendamentos
  WHERE id = p_agendamento_id AND pet_id = v_pet_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Agendamento mudou. Atualize a página'; END IF;

  IF COALESCE(v_ag.plano, 'Avulso') <> 'Avulso'
     OR lower(trim(COALESCE(v_ag.status, ''))) NOT IN
       ('concluído','concluido','realizado','compareceu','finalizado') THEN
    RAISE EXCEPTION 'Somente banho avulso concluído pode ser convertido';
  END IF;

  IF EXISTS (
    SELECT 1 FROM public.conversoes_avulso_plano
    WHERE agendamento_avulso_id = v_ag.id
  ) THEN
    RAISE EXCEPTION 'Este banho já foi convertido';
  END IF;

  PERFORM 1 FROM public.atendimentos WHERE agendamento_id = v_ag.id ORDER BY id FOR UPDATE;

  -- Somente valores efetivamente recebidos compõem o crédito.
  -- SUM evita perder pagamentos quando há mais de um registro.
  SELECT COALESCE(round(SUM(a.valor), 2), 0)
  INTO v_credito
  FROM public.atendimentos a
  WHERE a.agendamento_id = v_ag.id
    AND a.data_pagamento IS NOT NULL
    AND a.valor > 0;

  -- Identificador opcional do atendimento financeiro original.
  SELECT a.id INTO v_atendimento_id
  FROM public.atendimentos a
  WHERE a.agendamento_id = v_ag.id
    AND a.data_pagamento IS NOT NULL
    AND a.valor > 0
  ORDER BY a.data_pagamento DESC, a.criado_em DESC
  LIMIT 1;

  IF v_credito > p_valor_plano THEN
    RAISE EXCEPTION 'Os pagamentos avulsos superam o valor do novo plano; revise manualmente';
  END IF;

  IF EXISTS (
    SELECT 1 FROM public.agendamentos a
    WHERE a.pet_id = v_ag.pet_id
      AND a.id <> v_ag.id
      AND COALESCE(a.plano, 'Avulso') IN ('Quinzenal','Mensal')
      AND lower(COALESCE(a.status, '')) NOT IN ('cancelado','cancelada')
      AND a.data >= v_ag.data
  ) THEN
    RAISE EXCEPTION 'Há agendamentos de plano ativos a partir desta data; revise antes de converter';
  END IF;

  SELECT GREATEST(
    COALESCE((SELECT max(ciclo) FROM public.agendamentos WHERE pet_id = v_ag.pet_id), 0),
    COALESCE((SELECT max(ciclo) FROM public.pagamentos_planos WHERE pet_id = v_ag.pet_id), 0),
    COALESCE((SELECT max(ciclo) FROM public.conversoes_avulso_plano WHERE pet_id = v_ag.pet_id), 0)
  ) + 1 INTO v_ciclo;

  v_qtd := CASE WHEN p_plano = 'Quinzenal' THEN 2 ELSE 4 END;
  v_intervalo := CASE WHEN p_plano = 'Quinzenal' THEN 15 ELSE 7 END;
  v_turno := COALESCE(NULLIF(p_turno, ''), v_pet.turno, 'Manhã');
  v_horario := CASE WHEN v_turno = 'Tarde' THEN '13:00'::time ELSE '08:30'::time END;
  v_primeira_data_futura := GREATEST(v_ag.data + v_intervalo, (statement_timestamp() AT TIME ZONE 'America/Sao_Paulo')::date + 1);

  INSERT INTO public.conversoes_avulso_plano
    (pet_id, agendamento_avulso_id, atendimento_original_id, ciclo,
     plano_destino, valor_plano, credito_avulso)
  VALUES
    (v_ag.pet_id, v_ag.id, v_atendimento_id, v_ciclo,
     p_plano, p_valor_plano, v_credito)
  RETURNING id INTO v_id;

  -- O avulso passa a ser o primeiro banho do plano; deixa de existir
  -- como cobrança avulsa independente. Seus recebimentos permanecem históricos.
  UPDATE public.agendamentos
  SET plano = p_plano,
      ciclo = v_ciclo,
      numero_banho = 1,
      valor_total = p_valor_plano,
      pagamento_status = CASE WHEN v_credito >= p_valor_plano THEN 'Pago' ELSE 'Pendente' END
  WHERE id = v_ag.id;

  FOR v_i IN 2..v_qtd LOOP
    INSERT INTO public.agendamentos
      (pet_id, servico_id, data, horario, status, observacoes,
       valor_total, servico_nome, plano, numero_banho, ciclo, pagamento_status)
    VALUES
      (v_ag.pet_id, v_ag.servico_id,
       v_primeira_data_futura + ((v_i - 2) * v_intervalo),
       v_horario, 'Agendado', v_ag.observacoes, p_valor_plano,
       v_ag.servico_nome, p_plano, v_i, v_ciclo,
       CASE WHEN v_credito >= p_valor_plano THEN 'Pago' ELSE 'Pendente' END);
  END LOOP;

  UPDATE public.pets
  SET frequencia = p_plano,
      valor_total = p_valor_plano,
      data_inicio = v_ag.data,
      data_fim = v_primeira_data_futura + ((v_qtd - 2) * v_intervalo),
      turno = v_turno
  WHERE id = v_ag.pet_id;

  RETURN QUERY SELECT v_id, v_ciclo, v_credito, round(p_valor_plano - v_credito, 2);
END;
$function$;

CREATE OR REPLACE FUNCTION public.receber_saldo_conversao_agrominas(p_conversao_id uuid, p_valor numeric, p_forma_pagamento text)
 RETURNS TABLE(recebimento_id uuid, saldo_restante numeric, quitado boolean)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_conv public.conversoes_avulso_plano%ROWTYPE;
  v_pet_id uuid;
  v_recebido numeric;
  v_saldo numeric;
  v_id uuid;
BEGIN
  IF auth.uid() IS NULL OR NOT public.usuario_e_admin() THEN
    RAISE EXCEPTION 'Acesso restrito ao administrador';
  END IF;
  IF p_valor IS NULL OR p_valor IN ('NaN'::numeric, 'Infinity'::numeric)
     OR p_valor <= 0 OR p_valor <> round(p_valor, 2) OR trim(COALESCE(p_forma_pagamento,'')) = '' THEN
    RAISE EXCEPTION 'Valor e forma de pagamento são obrigatórios';
  END IF;
  SELECT pet_id INTO v_pet_id FROM public.conversoes_avulso_plano WHERE id = p_conversao_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'Conversão não encontrada'; END IF;
  PERFORM 1 FROM public.pets WHERE id = v_pet_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Pet não encontrado'; END IF;

  SELECT * INTO v_conv FROM public.conversoes_avulso_plano
  WHERE id = p_conversao_id AND pet_id = v_pet_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Conversão não encontrada'; END IF;
  SELECT COALESCE(sum(valor),0) INTO v_recebido
    FROM public.recebimentos_parciais_planos WHERE conversao_id = p_conversao_id;
  v_saldo := round(v_conv.valor_plano-v_conv.credito_avulso-v_recebido,2);
  IF round(p_valor,2) > v_saldo THEN
    RAISE EXCEPTION 'O pagamento excede o saldo restante de R$ %',v_saldo;
  END IF;
  INSERT INTO public.recebimentos_parciais_planos(conversao_id,valor,forma_pagamento)
    VALUES(p_conversao_id,round(p_valor,2),trim(p_forma_pagamento)) RETURNING id INTO v_id;
  v_saldo := round(v_saldo-p_valor,2);
  IF v_saldo <= 0 THEN
    UPDATE public.agendamentos SET pagamento_status = 'Pago',
      forma_pagamento_plano = trim(p_forma_pagamento)
    WHERE pet_id = v_conv.pet_id AND ciclo = v_conv.ciclo
      AND plano = v_conv.plano_destino;
  END IF;
  RETURN QUERY SELECT v_id,GREATEST(v_saldo,0),v_saldo <= 0;
END;
$function$;

COMMIT;
