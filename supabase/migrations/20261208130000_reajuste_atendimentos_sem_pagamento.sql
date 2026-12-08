BEGIN;

CREATE TABLE public.reajustes_agendamentos_agrominas (
  id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  pet_id uuid NOT NULL,
  autor uuid NOT NULL,
  frequencia text NOT NULL,
  valor_cadastro_anterior numeric,
  valor_novo numeric NOT NULL,
  confirmacao_explicita boolean NOT NULL,
  alteracoes jsonb NOT NULL,
  registrado_em timestamptz NOT NULL DEFAULT clock_timestamp()
);

ALTER TABLE public.reajustes_agendamentos_agrominas ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.reajustes_agendamentos_agrominas FROM PUBLIC, anon, authenticated, service_role;
GRANT SELECT ON public.reajustes_agendamentos_agrominas TO authenticated;
CREATE POLICY reajustes_agendamentos_admin ON public.reajustes_agendamentos_agrominas
  FOR SELECT TO authenticated USING (public.usuario_e_admin());

CREATE FUNCTION public.sincronizar_valor_pet_v2_agrominas(
  p_pet uuid, p_frequencia text, p_anterior numeric, p_valor numeric, p_confirmado boolean
)
RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  hoje date := (statement_timestamp() AT TIME ZONE 'America/Sao_Paulo')::date;
  grupo record;
  banho record;
  atendimento public.atendimentos%ROWTYPE;
  qtd_atendimentos integer;
  motivo text;
  bloqueio text;
  base numeric;
  antes jsonb;
  depois jsonb;
  alteracoes jsonb := '[]';
  motivos jsonb := '{}';
  anteriores numeric[] := '{}';
  atualizados integer := 0;
  preservados integer := 0;
  atualizados_grupo integer;
BEGIN
  -- A entrada de Cadastro já bloqueou o pet. A ordem é pet, agenda, atendimento.
  PERFORM 1 FROM public.agendamentos a WHERE a.pet_id = p_pet ORDER BY a.id FOR UPDATE;
  PERFORM 1 FROM public.atendimentos t
    JOIN public.agendamentos a ON a.id = t.agendamento_id
    WHERE a.pet_id = p_pet ORDER BY t.id FOR UPDATE OF t;

  FOR grupo IN
    SELECT a.ciclo, array_agg(a.id ORDER BY a.id) AS ids
    FROM public.agendamentos a
    WHERE a.pet_id = p_pet AND lower(btrim(coalesce(a.plano, 'Avulso'))) = p_frequencia
    GROUP BY a.ciclo, CASE WHEN p_frequencia = 'avulso' OR a.ciclo IS NULL THEN a.id END
  LOOP
    bloqueio := NULL;
    base := NULL;
    atualizados_grupo := 0;
    SELECT jsonb_object_agg(a.id, a.valor_total) INTO antes
    FROM public.agendamentos a WHERE a.id = ANY(grupo.ids);

    IF p_frequencia <> 'avulso' THEN
      IF grupo.ciclo IS NULL OR EXISTS (
        SELECT 1 FROM public.agendamentos a
        WHERE a.pet_id = p_pet AND a.ciclo = grupo.ciclo
          AND lower(btrim(coalesce(a.plano, 'Avulso'))) NOT IN ('avulso', p_frequencia)
      ) THEN
        bloqueio := 'ciclo_inconsistente';
      ELSIF EXISTS (SELECT 1 FROM public.conversoes_avulso_plano c WHERE c.pet_id = p_pet AND c.ciclo = grupo.ciclo) THEN
        bloqueio := 'conversao';
      ELSIF EXISTS (SELECT 1 FROM public.pagamentos_planos p WHERE p.pet_id = p_pet AND p.ciclo = grupo.ciclo)
        OR EXISTS (
          SELECT 1 FROM public.agendamentos a
          LEFT JOIN public.atendimentos t ON t.agendamento_id = a.id
          WHERE a.id = ANY(grupo.ids)
            AND (lower(btrim(coalesce(a.pagamento_status, ''))) <> 'pendente'
              OR nullif(btrim(a.forma_pagamento_plano), '') IS NOT NULL
              OR nullif(btrim(t.forma_pagamento), '') IS NOT NULL OR t.data_pagamento IS NOT NULL)
        ) THEN
        bloqueio := 'financeiro';
      ELSE
        base := public.valor_base_ciclo_agrominas(p_pet, grupo.ciclo);
        IF base IS NULL THEN
          bloqueio := 'ciclo_inconsistente';
        ELSIF NOT p_confirmado AND base IS DISTINCT FROM p_anterior AND base IS DISTINCT FROM p_valor THEN
          bloqueio := 'valor_individual';
        END IF;
      END IF;
    END IF;

    FOR banho IN SELECT a.* FROM public.agendamentos a WHERE a.id = ANY(grupo.ids) ORDER BY a.id LOOP
      motivo := bloqueio;
      SELECT count(*) INTO qtd_atendimentos FROM public.atendimentos t WHERE t.agendamento_id = banho.id;
      atendimento := NULL;
      IF qtd_atendimentos = 1 THEN
        SELECT * INTO atendimento FROM public.atendimentos t WHERE t.agendamento_id = banho.id;
      END IF;

      IF banho.data IS NULL OR banho.data < hoje THEN
        motivo := 'anterior';
      ELSIF lower(btrim(coalesce(banho.status, ''))) IN ('cancelado', 'cancelada') THEN
        motivo := 'cancelado';
      ELSIF motivo IS NULL THEN
        IF EXISTS (
          SELECT 1 FROM public.conversoes_avulso_plano c
          WHERE c.agendamento_avulso_id = banho.id OR c.atendimento_original_id = atendimento.id
        ) THEN
          motivo := 'conversao';
        ELSIF lower(btrim(coalesce(banho.pagamento_status, ''))) <> 'pendente'
          OR nullif(btrim(banho.forma_pagamento_plano), '') IS NOT NULL
          OR EXISTS (
            SELECT 1 FROM public.atendimentos t WHERE t.agendamento_id = banho.id
              AND (nullif(btrim(t.forma_pagamento), '') IS NOT NULL OR t.data_pagamento IS NOT NULL)
          ) THEN
          motivo := 'financeiro';
        ELSIF qtd_atendimentos > 1 OR (atendimento.id IS NOT NULL
          AND (atendimento.data IS DISTINCT FROM banho.data OR atendimento.pet_id IS DISTINCT FROM p_pet)) THEN
          motivo := 'atendimento_inconsistente';
        ELSIF banho.valor_total IS NOT DISTINCT FROM p_valor
          AND (atendimento.id IS NULL OR atendimento.valor IS NOT DISTINCT FROM p_valor)
          AND (p_frequencia = 'avulso' OR base IS NOT DISTINCT FROM p_valor) THEN
          motivo := 'ja_sincronizado';
        ELSIF NOT p_confirmado AND (
          (p_frequencia = 'avulso' AND banho.valor_total IS DISTINCT FROM p_anterior
            AND banho.valor_total IS DISTINCT FROM p_valor)
          OR (atendimento.id IS NOT NULL AND coalesce(atendimento.valor, 0) <> 0
            AND atendimento.valor IS DISTINCT FROM banho.valor_total
            AND atendimento.valor IS DISTINCT FROM p_valor)
        ) THEN
          motivo := 'valor_individual';
        END IF;
      END IF;

      IF motivo IS NOT NULL THEN
        preservados := preservados + 1;
        motivos := jsonb_set(motivos, ARRAY[motivo], to_jsonb(coalesce((motivos->>motivo)::integer, 0) + 1));
        CONTINUE;
      END IF;

      UPDATE public.agendamentos a SET valor_total = p_valor
        WHERE a.id = banho.id AND a.valor_total IS DISTINCT FROM p_valor;
      UPDATE public.atendimentos t SET valor = p_valor
        WHERE t.id = atendimento.id AND t.valor IS DISTINCT FROM p_valor;

      atualizados := atualizados + 1;
      atualizados_grupo := atualizados_grupo + 1;
      IF banho.valor_total IS NOT NULL AND banho.valor_total IS DISTINCT FROM p_valor
        AND NOT (banho.valor_total = ANY(anteriores)) THEN
        anteriores := array_append(anteriores, banho.valor_total);
      END IF;
      IF atendimento.id IS NOT NULL AND atendimento.valor IS DISTINCT FROM p_valor
        AND atendimento.valor IS NOT NULL AND NOT (atendimento.valor = ANY(anteriores)) THEN
        anteriores := array_append(anteriores, atendimento.valor);
      END IF;
      alteracoes := alteracoes || jsonb_build_array(jsonb_build_object(
        'agendamento_id', banho.id, 'valor_agendamento_anterior', banho.valor_total,
        'atendimento_id', atendimento.id, 'valor_atendimento_anterior', atendimento.valor
      ));
    END LOOP;

    IF p_frequencia <> 'avulso' AND atualizados_grupo > 0 THEN
      SELECT jsonb_object_agg(a.id, a.valor_total) INTO depois
      FROM public.agendamentos a WHERE a.id = ANY(grupo.ids);
      IF antes IS DISTINCT FROM depois OR base IS DISTINCT FROM p_valor THEN
        INSERT INTO public.reajustes_valor_ciclo (
          pet_id, ciclo, valor_anterior, valor_novo, banhos_antes, banhos_depois, origem, autor
        ) VALUES (p_pet, grupo.ciclo, base, p_valor, antes, depois, 'cadastro', auth.uid());
      END IF;
    END IF;
  END LOOP;

  IF atualizados > 0 THEN
    INSERT INTO public.reajustes_agendamentos_agrominas (
      pet_id, autor, frequencia, valor_cadastro_anterior, valor_novo, confirmacao_explicita, alteracoes
    ) VALUES (p_pet, auth.uid(), p_frequencia, p_anterior, p_valor, p_confirmado, alteracoes);
  ELSIF preservados = 0 THEN
    motivos := '{"sem_agendamentos":0}';
  END IF;

  RETURN jsonb_build_object('valor_anterior', p_anterior, 'valor_novo', p_valor,
    'valores_anteriores', anteriores, 'atualizados', atualizados, 'preservados', preservados, 'motivos', motivos);
END
$$;

-- Registra o comparecimento com o valor vigente mesmo se a Agenda estava aberta
-- durante um reajuste. A inserção sem recebimento não cria uma segunda cobrança.
CREATE FUNCTION public.sincronizar_valor_comparecimento_agrominas()
RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
DECLARE
  valor_atual numeric;
BEGIN
  IF NEW.agendamento_id IS NOT NULL AND NEW.forma_pagamento IS NULL AND NEW.data_pagamento IS NULL
    AND NEW.data >= (statement_timestamp() AT TIME ZONE 'America/Sao_Paulo')::date THEN
    SELECT a.valor_total INTO valor_atual FROM public.agendamentos a
      WHERE a.id = NEW.agendamento_id AND a.pet_id = NEW.pet_id
        AND a.data = NEW.data FOR UPDATE;
    IF FOUND THEN
      IF EXISTS (SELECT 1 FROM public.atendimentos t WHERE t.agendamento_id = NEW.agendamento_id) THEN
        RAISE EXCEPTION 'Já existe atendimento para este agendamento. Atualize a Agenda.';
      END IF;
      NEW.valor := coalesce(valor_atual, 0);
    END IF;
  END IF;
  RETURN NEW;
END
$$;

CREATE TRIGGER trg_sincronizar_valor_comparecimento
  BEFORE INSERT ON public.atendimentos FOR EACH ROW
  EXECUTE FUNCTION public.sincronizar_valor_comparecimento_agrominas();

CREATE FUNCTION public.salvar_reajuste_pet_v2_agrominas(
  p_pet uuid, p_valor_anterior numeric, p_dados jsonb, p_confirmar_reaplicacao boolean DEFAULT false
)
RETURNS jsonb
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

  IF atual IS DISTINCT FROM dados.valor_total OR p_confirmar_reaplicacao IS TRUE THEN
    RETURN public.sincronizar_valor_pet_v2_agrominas(
      p_pet, lower(btrim(dados.frequencia)), atual, dados.valor_total, p_confirmar_reaplicacao IS TRUE
    );
  END IF;
  RETURN jsonb_build_object('valor_anterior', atual, 'valor_novo', dados.valor_total,
    'valores_anteriores', '[]'::jsonb, 'atualizados', 0, 'preservados', 0,
    'motivos', '{"mesmo_valor":0}'::jsonb);
END
$$;

CREATE OR REPLACE FUNCTION public.salvar_reajuste_pet_agrominas(
  p_pet uuid, p_valor_anterior numeric, p_dados jsonb
)
RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  PERFORM public.salvar_reajuste_pet_v2_agrominas(p_pet, p_valor_anterior, p_dados, false);
END
$$;

REVOKE ALL ON FUNCTION public.salvar_reajuste_pet_v2_agrominas(uuid, numeric, jsonb, boolean),
  public.sincronizar_valor_pet_v2_agrominas(uuid, text, numeric, numeric, boolean),
  public.sincronizar_valor_comparecimento_agrominas()
  FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.salvar_reajuste_pet_v2_agrominas(uuid, numeric, jsonb, boolean)
  TO authenticated;

COMMIT;
