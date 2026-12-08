BEGIN;

-- Desativa novos reajustes automáticos. Mantém a trilha de auditoria e a
-- cobrança autorizada dos ciclos já reajustados, inclusive após estorno.
-- O Cadastro continua salvando o preço do pet e Corrigir valor permanece ativo.
CREATE OR REPLACE FUNCTION public.sincronizar_valor_pet_agrominas(p_pet uuid, p_valor numeric)
RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $$
BEGIN
  RETURN;
END
$$;

COMMIT;
