BEGIN;

-- Executar depois de voltar à versão da aplicação que não chama estes RPCs.
DROP FUNCTION public.registrar_pagamento_avulso_agrominas(uuid, numeric, text, date);
DROP FUNCTION public.corrigir_valor_avulso_agrominas(uuid, numeric);
DROP FUNCTION public.alterar_cobranca_plano_sem_recebimento_agrominas(uuid, integer, text);

COMMIT;
