BEGIN;

LOCK TABLE public.configuracoes IN ACCESS EXCLUSIVE MODE;

-- Guarda somente horários, inclusive padrões definidos antes da migração.
CREATE TABLE public.horarios_configuracao_antes_padronizacao (
  configuracao_id bigint PRIMARY KEY,
  manha time,
  tarde time
);
CREATE TABLE public.horarios_defaults_antes_padronizacao (
  coluna name PRIMARY KEY,
  expressao text
);
ALTER TABLE public.horarios_configuracao_antes_padronizacao ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.horarios_defaults_antes_padronizacao ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.horarios_configuracao_antes_padronizacao,
  public.horarios_defaults_antes_padronizacao FROM PUBLIC, anon, authenticated, service_role;

INSERT INTO public.horarios_configuracao_antes_padronizacao
  SELECT id, horario_manha_inicio, horario_tarde_inicio FROM public.configuracoes
  WHERE horario_manha_inicio IS DISTINCT FROM time '08:30'
    OR horario_tarde_inicio IS DISTINCT FROM time '13:00';
INSERT INTO public.horarios_defaults_antes_padronizacao
  SELECT a.attname, pg_get_expr(d.adbin, d.adrelid)
  FROM pg_attribute a LEFT JOIN pg_attrdef d ON d.adrelid = a.attrelid AND d.adnum = a.attnum
  WHERE a.attrelid = 'public.configuracoes'::regclass
    AND a.attname IN ('horario_manha_inicio', 'horario_tarde_inicio');

UPDATE public.configuracoes c
SET horario_manha_inicio = time '08:30', horario_tarde_inicio = time '13:00'
FROM public.horarios_configuracao_antes_padronizacao h WHERE h.configuracao_id = c.id;

ALTER TABLE public.configuracoes
  ALTER COLUMN horario_manha_inicio SET DEFAULT time '08:30',
  ALTER COLUMN horario_tarde_inicio SET DEFAULT time '13:00',
  ADD CONSTRAINT configuracoes_inicio_turnos_agrominas CHECK (
    horario_manha_inicio IS NOT DISTINCT FROM time '08:30'
    AND horario_tarde_inicio IS NOT DISTINCT FROM time '13:00'
  );

COMMIT;
