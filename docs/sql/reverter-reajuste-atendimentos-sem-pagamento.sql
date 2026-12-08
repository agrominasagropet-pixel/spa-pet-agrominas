BEGIN;

-- Desativa novos reajustes v2 mantendo o contrato do Cadastro e as
-- autorizações e auditorias já gravadas, inclusive para recebimentos futuros.
CREATE OR REPLACE FUNCTION public.sincronizar_valor_pet_v2_agrominas(
  p_pet uuid, p_frequencia text, p_anterior numeric, p_valor numeric, p_confirmado boolean
)
RETURNS jsonb
LANGUAGE sql SECURITY DEFINER SET search_path = ''
AS $$
  SELECT jsonb_build_object('valor_anterior', p_anterior, 'valor_novo', p_valor,
    'valores_anteriores', '[]'::jsonb, 'atualizados', 0, 'preservados', 0,
    'motivos', '{"sincronizacao_desativada":0}'::jsonb)
$$;

COMMIT;
