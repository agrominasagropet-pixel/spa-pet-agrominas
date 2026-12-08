BEGIN;

ALTER TABLE public.configuracoes DROP CONSTRAINT configuracoes_inicio_turnos_agrominas;

UPDATE public.configuracoes c
SET horario_manha_inicio = h.manha, horario_tarde_inicio = h.tarde
FROM public.horarios_configuracao_antes_padronizacao h
WHERE h.configuracao_id = c.id;

DO $$
DECLARE
  registro record;
BEGIN
  FOR registro IN SELECT coluna, expressao FROM public.horarios_defaults_antes_padronizacao
  LOOP
    IF registro.expressao IS NULL THEN
      EXECUTE format('ALTER TABLE public.configuracoes ALTER COLUMN %I DROP DEFAULT', registro.coluna);
    ELSE
      EXECUTE format('ALTER TABLE public.configuracoes ALTER COLUMN %I SET DEFAULT %s',
        registro.coluna, registro.expressao);
    END IF;
  END LOOP;
END
$$;

DROP TABLE public.horarios_configuracao_antes_padronizacao, public.horarios_defaults_antes_padronizacao;
COMMIT;
