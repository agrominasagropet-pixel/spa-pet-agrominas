const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const ts = require('typescript');
const Module = require('node:module');

// Compila somente o módulo puro em memória; não carrega Supabase ou páginas.
const filename = path.resolve(__dirname, '../lib/conferencia-financeira.ts');
const compiled = ts.transpileModule(fs.readFileSync(filename, 'utf8'), {
  compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2019 },
});
const loaded = new Module(filename, module);
loaded._compile(compiled.outputText, filename);
const { cobrancaCancelada, podeCancelarCobrancaComum, conferirConversoes } = loaded.exports;
const financeiroFile = path.resolve(__dirname, '../lib/financeiro.ts');
const financeiroModule = new Module(financeiroFile, module);
financeiroModule.require = name => name === './conferencia-financeira' ? loaded.exports : require(name);
financeiroModule._compile(ts.transpileModule(fs.readFileSync(financeiroFile, 'utf8'), {
  compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2019 },
}).outputText, financeiroFile);
const { extraRecebimentoConfirmado, resumirCiclo, resumirAvulso, validarRecebimentoLegado } = financeiroModule.exports;
const calendarioFile = path.resolve(__dirname, '../lib/calendario.ts');
const calendarioModule = new Module(calendarioFile, module);
calendarioModule._compile(ts.transpileModule(fs.readFileSync(calendarioFile, 'utf8'), {
  compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2019 },
}).outputText, calendarioFile);
const requireSeguro = name => name === '@/lib/conferencia-financeira' ? loaded.exports : name === '@/lib/financeiro' ? financeiroModule.exports : name === '@/lib/calendario' ? calendarioModule.exports : {};

const conversao = { id: 'c1', pet_id: 'pet1', ciclo: 2, valor_plano: 200, credito_avulso: 50, atendimento_original_id: 'at1' };
const agendamento = { pet_id: 'pet1', ciclo: 2, pagamento_status: 'Pendente' };
const original = { id: 'at1', valor: 50, forma_pagamento: 'Pix' };
function conferir({ conversoes = [conversao], parcelas = [], pagamentos = [], agendamentos = [agendamento], atendimentos = [original] } = {}) {
  return conferirConversoes(conversoes, parcelas, pagamentos, agendamentos, atendimentos);
}

test('cancelamento financeiro reconhece variantes sem confundir pendente ou pago', () => {
  for (const status of ['Cancelado', ' CANCELADA ', 'cancelado']) assert.equal(cobrancaCancelada(status), true);
  for (const status of ['Pago', 'Pendente', null, undefined]) assert.equal(cobrancaCancelada(status), false);
});
test('extra só confirma recebimento com status, forma e data real válidos', () => {
  assert.equal(extraRecebimentoConfirmado({ pagamento_status: 'Pendente', forma_pagamento: 'Pix', data_pagamento: '2026-11-17' }), false);
  assert.equal(extraRecebimentoConfirmado({ pagamento_status: 'Pago', forma_pagamento: null, data_pagamento: '2026-11-17' }), false);
  assert.equal(extraRecebimentoConfirmado({ pagamento_status: 'Pago', forma_pagamento: 'Pix', data_pagamento: null }), false);
  assert.equal(extraRecebimentoConfirmado({ pagamento_status: 'Pago', forma_pagamento: 'Pix', data_pagamento: '2026-02-31' }), false);
  assert.equal(extraRecebimentoConfirmado({ pagamento_status: 'Pago', forma_pagamento: 'Pix', data_pagamento: '2026-11-17' }), true);
});
test('cancelamento comum bloqueia somente o ciclo convertido do mesmo pet', () => {
  assert.equal(podeCancelarCobrancaComum('pet1', 2, [conversao]), false);
  assert.equal(podeCancelarCobrancaComum('pet1', 1, [conversao]), true);
  assert.equal(podeCancelarCobrancaComum('pet2', 2, [conversao]), true);
  assert.equal(podeCancelarCobrancaComum('pet1', null, []), false);
});
test('crédito e parcelas legítimos, inclusive quitação exata, não geram alerta', () => {
  assert.deepEqual(conferir(), []);
  assert.deepEqual(conferir({ parcelas: [{ conversao_id: 'c1', valor: 150 }] }), []);
});
test('pagamento comum coexistente é sinalizado sem compensação ou mutação', () => {
  const entrada = { pagamentos: [{ pet_id: 'pet1', ciclo: 2, valor: 200 }], parcelas: [{ conversao_id: 'c1', valor: 40 }] };
  const antes = JSON.stringify(entrada);
  assert.match(conferir(entrada)[0].mensagem, /possível duplicidade/);
  assert.equal(JSON.stringify(entrada), antes);
  assert.deepEqual(conferir({ pagamentos: [{ pet_id: 'pet2', ciclo: 2 }] }), []);
});
test('cancelamento comum em ciclo convertido avisa que saldo, crédito e parcelas permanecem', () => {
  const avisos = conferir({ agendamentos: [{ ...agendamento, pagamento_status: 'Cancelado' }], parcelas: [{ conversao_id: 'c1', valor: 40 }] });
  assert.match(avisos[0].mensagem, /não cancela o saldo/);
});
test('crédito excedente e parcelas excedentes são sinalizados em centavos', () => {
  assert.ok(conferir({ parcelas: [{ conversao_id: 'c1', valor: 150.01 }] }).some(a => /superam/.test(a.mensagem)));
  assert.deepEqual(conferir({ parcelas: [{ conversao_id: 'outra', valor: 999 }] }), []);
});
test('crédito sem suporte após estorno ou com valor divergente exige conferência', () => {
  for (const at of [{ ...original, forma_pagamento: null }, { ...original, valor: 30 }]) {
    assert.ok(conferir({ atendimentos: [at] }).some(a => /crédito.*diverge/.test(a.mensagem)));
  }
});
test('conversão sem agendamentos ou atendimento original permanece identificável', () => {
  const avisos = conferir({ agendamentos: [], atendimentos: [] });
  assert.equal(avisos.length, 2);
  assert.ok(avisos.every(a => a.petId === 'pet1' && a.ciclo === 2));
});
test('conversões duplicadas e valores inválidos são sinalizados', () => {
  assert.ok(conferir({ conversoes: [conversao, { ...conversao, id: 'c2' }] }).some(a => /mais de uma conversão/.test(a.mensagem)));
  assert.ok(conferir({ parcelas: [{ conversao_id: 'c1', valor: -1 }] }).some(a => /valores inválidos/.test(a.mensagem)));
});

// Executa o callback real de useMemo do relatório, sem montar a interface ou
// importar o cliente Supabase. As funções auxiliares vêm do próprio arquivo.
const reportSource = fs.readFileSync(path.resolve(__dirname, '../app/relatorios/page.tsx'), 'utf8');
const reportAst = ts.createSourceFile('page.tsx', reportSource, ts.ScriptTarget.Latest, true, ts.ScriptKind.TSX);
const pageFunction = reportAst.statements.find(n => ts.isFunctionDeclaration(n) && n.name?.text === 'RelatoriosPage');
const declaration = pageFunction.body.statements
  .filter(ts.isVariableStatement).flatMap(n => [...n.declarationList.declarations])
  .find(n => n.name.getText(reportAst) === 'dados');
const reportProgram = reportSource.slice(0, pageFunction.getStart(reportAst)) + '\nconst calcular = ' + declaration.initializer.arguments[0].getText(reportAst) + ';';
const reportJs = ts.transpileModule(reportProgram, { compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2019 } }).outputText;
function relatorio(overrides = {}) {
  const inputs = { pets: [], clientes: [], conversoes: [], parcelas: [], pagamentosPlanos: [], agendamentos: [], atendimentos: [], extras: [], ...overrides };
  const executar = new Function('require', 'exports', ...Object.keys(inputs), reportJs + '\nreturn calcular();');
  return executar(requireSeguro, {}, ...Object.values(inputs));
}
const banho = { id: 'ag1', pet_id: 'pet1', ciclo: 2, plano: 'Mensal', data: '2026-11-01', status: 'Concluído', pagamento_status: 'Cancelado', valor_total: 200 };
const atendimento = { ...original, agendamento_id: 'ag1', pet_id: 'pet1', data: '2026-11-01', data_pagamento: '2026-11-01' };
test('relatório exclui cobrança cancelada mas preserva banho realizado e receitas de extras', () => {
  const resultado = relatorio({ agendamentos: [banho], atendimentos: [atendimento], extras: [{ id: 'ex1', pet_id: 'pet1', agendamento_id: 'ag1', pagamento_status: 'Pago', forma_pagamento: 'Pix', valor: 20, data_pagamento: '2026-11-01' }] });
  assert.equal(resultado.pendentes.length, 0);
  assert.equal(resultado.linhas.length, 1);
  assert.equal(resultado.receitas.length, 1);
  assert.equal(resultado.receitas[0].valor, 20);
});
test('relatório mantém cobrança comum pendente e usa mesma regra do Pagamentos para cancelamento misto', () => {
  assert.equal(relatorio({ agendamentos: [{ ...banho, pagamento_status: 'Pendente' }] }).pendentes[0].valor, 200);
  assert.equal(relatorio({ agendamentos: [banho, { ...banho, id: 'ag2', pagamento_status: 'Pendente' }] }).pendentes.length, 0);
});
test('relatório não cancela saldo convertido por marcação de cancelamento comum', () => {
  const resultado = relatorio({ agendamentos: [banho], atendimentos: [atendimento], conversoes: [{ ...conversao, agendamento_avulso_id: 'ag1' }], parcelas: [{ id: 'par1', conversao_id: 'c1', valor: 40, data_pagamento: '2026-11-02' }] });
  assert.equal(resultado.pendentes[0].valor, 110);
  assert.equal(resultado.linhas.length, 1);
  assert.equal(resultado.receitas.reduce((s, r) => s + r.valor, 0), 90);
});
test('relatório preserva pagamento comum mesmo em cobrança cancelada', () => {
  const resultado = relatorio({ agendamentos: [banho], pagamentosPlanos: [{ id: 'pg1', pet_id: 'pet1', ciclo: 2, valor: 200, data_pagamento: '2026-11-01' }] });
  assert.equal(resultado.receitas[0].valor, 200);
  assert.equal(resultado.pendentes.length, 0);
});

const paymentsSource = fs.readFileSync(path.resolve(__dirname, '../app/pagamentos/page.tsx'), 'utf8');
const paymentsAst = ts.createSourceFile('page.tsx', paymentsSource, ts.ScriptTarget.Latest, true, ts.ScriptKind.TSX);
const paymentsFunction = paymentsAst.statements.find(n => ts.isFunctionDeclaration(n) && n.name?.text === 'PagamentosPage');
const linesDeclaration = paymentsFunction.body.statements.filter(ts.isVariableStatement)
  .flatMap(n => [...n.declarationList.declarations]).find(n => n.name.getText(paymentsAst) === 'linhas');
const paymentsProgram = paymentsSource.slice(0, paymentsFunction.getStart(paymentsAst)) + '\nconst calcular = ' + linesDeclaration.initializer.arguments[0].getText(paymentsAst) + ';';
const paymentsJs = ts.transpileModule(paymentsProgram, { compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2019 } }).outputText;
function linhasPagamentos(overrides = {}) {
  const inputs = { pets: [], clientes: [], conversoes: [], parcelas: [], pagamentos: [], agendamentos: [], atendimentos: [], extras: [], ...overrides };
  const executar = new Function('require', 'exports', ...Object.keys(inputs), paymentsJs + '\nreturn calcular();');
  return executar(requireSeguro, {}, ...Object.values(inputs));
}
test('Pagamentos preserva crédito, parcela e pagamento comum coexistentes sem abater automaticamente', () => {
  const linhas = linhasPagamentos({ agendamentos: [banho], atendimentos: [atendimento], conversoes: [conversao], parcelas: [{ id: 'par1', conversao_id: 'c1', valor: 40 }], pagamentos: [{ id: 'pg1', pet_id: 'pet1', ciclo: 2, valor: 200 }] });
  assert.equal(linhas.find(l => l.chave === 'conversao-c1').valor, 110);
  assert.equal(linhas.find(l => l.chave === 'parcela-par1').valor, 40);
  assert.equal(linhas.find(l => l.chave === 'plano-pago-pg1').valor, 200);
  assert.equal(linhas.find(l => l.chave === 'avulso-at1').valor, 50);
});
test('Pagamentos e Relatórios excluem cobrança comum cancelada sem remover o atendimento', () => {
  const inputs = { agendamentos: [banho], atendimentos: [atendimento] };
  assert.equal(linhasPagamentos(inputs).filter(l => l.situacao === 'pendente').length, 0);
  assert.equal(relatorio(inputs).pendentes.length, 0);
  assert.equal(relatorio(inputs).linhas.length, 1);
});

test('plano comum parcial mantém saldo e não fica quitado por flag legada', () => {
  const resumo = resumirCiclo([{ ...banho, pagamento_status: 'Pago' }], [{ pet_id: 'pet1', ciclo: 2, valor: 40 }], [], []);
  assert.equal(resumo.saldo, 160);
  assert.equal(resumo.estado, 'parcial');
});
test('parcelas comuns são somadas em centavos sem multiplicar valor do ciclo', () => {
  const resumo = resumirCiclo([{ ...banho, pagamento_status: 'Pendente' }, { ...banho, pagamento_status: 'Pendente' }], [{ pet_id: 'pet1', ciclo: 2, valor: 40 }, { pet_id: 'pet1', ciclo: 2, valor: 160 }], [], []);
  assert.equal(resumo.valor, 200);
  assert.equal(resumo.recebido, 200);
  assert.equal(resumo.estado, 'pago');
});
test('marca de pago sem recebimento é conferência, nunca confirmação', () => {
  assert.equal(resumirCiclo([{ ...banho, pagamento_status: 'Pago' }], [], [], []).estado, 'conferir');
});
test('avulso parcial conserva valor original e saldo; crédito convertido não é nova receita', () => {
  const resumo = resumirAvulso(100, [{ valor: 40, forma_pagamento: 'Pix' }]);
  assert.equal(resumo.valor, 100);
  assert.equal(resumo.saldo, 60);
  assert.equal(resumo.estado, 'parcial');
  const convertido = resumirCiclo([banho], [], [conversao], [{ conversao_id: 'c1', valor: 40 }]);
  assert.equal(convertido.recebido, 40);
  assert.equal(convertido.credito, 50);
  assert.equal(convertido.saldo, 110);
});
test('valores divergentes, excedentes e nulos ficam para conferir', () => {
  assert.equal(resumirCiclo([banho, { ...banho, valor_total: 300 }], [], [], []).estado, 'conferir');
  assert.equal(resumirAvulso(100, [{ valor: 110, forma_pagamento: 'Pix' }]).estado, 'conferir');
  assert.equal(resumirAvulso(null, []).estado, 'conferir');
});
test('fluxo legado rejeita zero, parcial, excedente e segunda parcela sem reescrever cobrança', () => {
  for (const valor of [0, -1, 40, 101, 100.001]) assert.ok(validarRecebimentoLegado(valor, 100));
  assert.ok(validarRecebimentoLegado(60, 60, true));
  assert.ok(validarRecebimentoLegado(100, null));
  assert.equal(validarRecebimentoLegado(100, 100), null);
});
test('conversão quitada não inventa recebimento zero', () => {
  const linhas = linhasPagamentos({ agendamentos: [banho], atendimentos: [atendimento], conversoes: [conversao], parcelas: [{ id: 'par1', conversao_id: 'c1', valor: 150 }] });
  assert.equal(linhas.some(l => l.chave === 'conversao-c1'), false);
  assert.equal(linhas.filter(l => l.situacao === 'pago').length, 2);
});
test('saldo parcial comum concilia entre Pagamentos e Relatórios', () => {
  const ag = { ...banho, pagamento_status: 'Pago' };
  const pg = { id: 'pg1', pet_id: 'pet1', ciclo: 2, valor: 40 };
  assert.equal(linhasPagamentos({ agendamentos: [ag], pagamentos: [pg] }).find(l => l.chave.startsWith('saldo-plano-')).valor, 160);
  assert.equal(relatorio({ agendamentos: [ag], pagamentosPlanos: [pg] }).pendentes[0].valor, 160);
});
test('plano soma extras ativos uma vez e desconta extra pago, recebimentos e crédito convertido', () => {
  const extras = [
    { valor: 10, pagamento_status: 'Pago', forma_pagamento: 'Pix', data_pagamento: '2026-11-01' },
    { valor: 20, pagamento_status: 'Pendente' },
    { valor: 30, pagamento_status: 'Cancelado' },
  ];
  const comum = resumirCiclo([{ ...banho, pagamento_status: 'Pendente' }], [{ pet_id: 'pet1', ciclo: 2, valor: 40 }], [], [], extras);
  assert.equal(comum.valor, 230);
  assert.equal(comum.recebido, 50);
  assert.equal(comum.recebidoExtras, 10);
  assert.equal(comum.saldo, 180);
  assert.equal(comum.estado, 'parcial');
  const convertido = resumirCiclo([{ ...banho, pagamento_status: 'Pendente' }], [], [conversao], [{ conversao_id: 'c1', valor: 40 }], extras);
  assert.equal(convertido.valor, 230);
  assert.equal(convertido.recebido, 50);
  assert.equal(convertido.credito, 50);
  assert.equal(convertido.saldo, 130);
});
test('crédito só reduz o saldo quando o recebimento original é confirmado e compatível', () => {
  const grupo = [{ ...banho, pagamento_status: 'Pendente' }];
  const semOrigem = resumirCiclo(grupo, [], [conversao], [], [], []);
  assert.equal(semOrigem.credito, 0);
  assert.equal(semOrigem.saldo, 200);
  assert.equal(semOrigem.estado, 'conferir');
  const divergente = resumirCiclo(grupo, [], [conversao], [], [], [{ id: 'at1', valor: 30, forma_pagamento: 'Pix' }]);
  assert.equal(divergente.credito, 0);
  assert.equal(divergente.saldo, 200);
  assert.equal(divergente.estado, 'conferir');
  const confirmado = resumirCiclo(grupo, [], [conversao], [], [], [{ id: 'at1', valor: 50, forma_pagamento: 'Pix' }]);
  assert.equal(confirmado.credito, 50);
  assert.equal(confirmado.saldo, 150);
});
test('avulso soma extras ativos, preserva parcial e mantém extras de principal cancelado', () => {
  const extras = [
    { valor: 10, pagamento_status: 'Pago', forma_pagamento: 'Pix', data_pagamento: '2026-11-01' },
    { valor: 20, pagamento_status: 'Pendente' },
    { valor: 30, pagamento_status: 'Cancelado' },
  ];
  const resumo = resumirAvulso(100, [{ valor: 40, forma_pagamento: 'Pix' }], 'Pendente', extras);
  assert.equal(resumo.valor, 130);
  assert.equal(resumo.recebido, 50);
  assert.equal(resumo.saldo, 80);
  assert.equal(resumo.estado, 'parcial');
  const cancelado = resumirAvulso(100, [], 'Cancelado', [{ valor: 20, pagamento_status: 'Pendente' }]);
  assert.equal(cancelado.valor, 20);
  assert.equal(cancelado.saldo, 20);
  assert.equal(cancelado.estado, 'pendente');
  assert.equal(resumirAvulso(100, [], 'Pago').estado, 'conferir');
});
test('Pagamentos e Relatórios consolidam plano sem duplicar extras pendentes', () => {
  const ag = { ...banho, status: 'Concluído', pagamento_status: 'Pendente' };
  const pg = { id: 'pg-extra', pet_id: 'pet1', ciclo: 2, valor: 40 };
  const extras = [
    { id: 'ex-pago', agendamento_id: 'ag1', pet_id: 'pet1', nome_servico: 'Pago', valor: 10, pagamento_status: 'Pago', forma_pagamento: 'Pix', data_pagamento: '2026-11-01' },
    { id: 'ex-pendente', agendamento_id: 'ag1', pet_id: 'pet1', nome_servico: 'Pendente', valor: 20, pagamento_status: 'Pendente', forma_pagamento: null, data_pagamento: null },
    { id: 'ex-cancelado', agendamento_id: 'ag1', pet_id: 'pet1', nome_servico: 'Cancelado', valor: 30, pagamento_status: 'Cancelado', forma_pagamento: null, data_pagamento: null },
  ];
  const linhas = linhasPagamentos({ agendamentos: [ag], pagamentos: [pg], extras });
  const saldo = linhas.find(l => l.chave === 'saldo-plano-pet1::2');
  assert.equal(saldo.valor, 160);
  assert.equal(saldo.totalCobranca, 230);
  assert.equal(saldo.saldoCobranca, 180);
  assert.deepEqual(saldo.extras.map(e => e.id), ['ex-pendente']);
  assert.equal(linhas.some(l => l.chave.includes('ex-pendente') && l.chave.startsWith('extras-')), false);
  assert.equal(linhas.find(l => l.chave === 'extra-pago-ex-pago').valor, 10);
  const resultado = relatorio({ agendamentos: [ag], pagamentosPlanos: [pg], extras });
  assert.equal(resultado.pendentes[0].valor, 180);
  assert.equal(resultado.outrasPendencias.length, 0);
});
test('plano de R$ 120 com extra de R$ 40 cobra R$ 160 até confirmar o recebimento', () => {
  const ag = { ...banho, status: 'Concluído', pagamento_status: 'Pendente', valor_total: 120 };
  const extraPendente = { id: 'ex-40', agendamento_id: 'ag1', pet_id: 'pet1', nome_servico: 'Adicional', valor: 40, pagamento_status: 'Pendente', forma_pagamento: null, data_pagamento: null };
  const resumo = resumirCiclo([ag], [], [], [], [extraPendente]);
  assert.equal(resumo.valor, 160);
  assert.equal(resumo.recebido, 0);
  assert.equal(resumo.saldo, 160);
  const linhaPagamento = linhasPagamentos({ agendamentos: [ag], extras: [extraPendente] }).find(l => l.chave === 'plano-pet1::2');
  assert.equal(linhaPagamento.totalCobranca, 160);
  assert.equal(linhaPagamento.saldoCobranca, 160);
  assert.equal(linhaPagamento.extras[0].valor, 40);
  const resultadoPendente = relatorio({ agendamentos: [ag], extras: [extraPendente] });
  assert.equal(resultadoPendente.pendentes[0].valor, 160);
  assert.equal(resultadoPendente.receitas.some(r => r.origem === 'Extra'), false);

  const semComprovacao = { ...extraPendente, pagamento_status: 'Pago' };
  const resumoSemComprovacao = resumirCiclo([ag], [], [], [], [semComprovacao]);
  assert.equal(resumoSemComprovacao.recebidoExtras, 0);
  assert.equal(resumoSemComprovacao.saldo, 160);
  const resultadoSemComprovacao = relatorio({ agendamentos: [ag], extras: [semComprovacao] });
  assert.equal(resultadoSemComprovacao.pendentes[0].valor, 160);
  assert.equal(resultadoSemComprovacao.receitas.some(r => r.origem === 'Extra'), false);
  const linhaSemComprovacao = linhasPagamentos({ agendamentos: [ag], extras: [semComprovacao] }).find(l => l.chave === 'plano-pet1::2');
  assert.equal(linhaSemComprovacao.saldoCobranca, 160);
  assert.deepEqual(linhaSemComprovacao.extras.map(e => e.id), ['ex-40']);
  const semData = { ...extraPendente, pagamento_status: 'Pago', forma_pagamento: 'Pix' };
  const resumoSemData = resumirCiclo([ag], [], [], [], [semData]);
  assert.equal(resumoSemData.recebidoExtras, 0);
  assert.equal(resumoSemData.saldo, 160);

  const confirmado = { ...extraPendente, pagamento_status: 'Pago', forma_pagamento: 'Pix', data_pagamento: '2026-11-17' };
  const resumoConfirmado = resumirCiclo([ag], [], [], [], [confirmado]);
  assert.equal(resumoConfirmado.recebidoExtras, 40);
  assert.equal(resumoConfirmado.saldo, 120);
  const resultadoConfirmado = relatorio({ agendamentos: [ag], extras: [confirmado] });
  assert.equal(resultadoConfirmado.pendentes[0].valor, 120);
  assert.equal(resultadoConfirmado.receitas.find(r => r.origem === 'Extra').valor, 40);
  const linhasConfirmadas = linhasPagamentos({ agendamentos: [ag], extras: [confirmado] });
  assert.equal(linhasConfirmadas.find(l => l.chave === 'plano-pet1::2').saldoCobranca, 120);
  assert.equal(linhasConfirmadas.find(l => l.chave === 'extra-pago-ex-40').valor, 40);
});
test('plano de R$ 120 mais extra de R$ 40 gera R$ 160 de receita após recebimento completo sem saldo ou duplicidade', () => {
  const ag = { ...banho, status: 'Concluído', pagamento_status: 'Pago', valor_total: 120 };
  const pagamentoPlano = { id: 'pg-120', pet_id: 'pet1', ciclo: 2, valor: 120, forma_pagamento: 'Pix', data_pagamento: '2026-11-17' };
  const extraPago = { id: 'ex-40', agendamento_id: 'ag1', pet_id: 'pet1', nome_servico: 'Adicional', valor: 40, pagamento_status: 'Pago', forma_pagamento: 'Pix', data_pagamento: '2026-11-17' };

  const resumo = resumirCiclo([ag], [pagamentoPlano], [], [], [extraPago]);
  assert.equal(resumo.valor, 160);
  assert.equal(resumo.recebido, 160);
  assert.equal(resumo.saldo, 0);
  assert.equal(resumo.estado, 'pago');

  const entradas = { agendamentos: [ag], pagamentos: [pagamentoPlano], extras: [extraPago] };
  const linhas = linhasPagamentos(entradas);
  assert.equal(linhas.filter(l => l.situacao === 'pendente').length, 0);
  assert.equal(linhas.filter(l => l.situacao === 'pago').reduce((s, l) => s + l.valor, 0), 160);

  const resultado = relatorio({ agendamentos: [ag], pagamentosPlanos: [pagamentoPlano], extras: [extraPago] });
  assert.equal(resultado.pendentes.length, 0);
  assert.equal(resultado.receitas.length, 2);
  assert.equal(resultado.receitas.reduce((s, r) => s + r.valor, 0), 160);
});
test('Relatórios consolidam avulso parcial com extras pagos e pendentes', () => {
  const avulso = { ...banho, id: 'av1', plano: 'Avulso', ciclo: null, status: 'Concluído', pagamento_status: 'Pendente', valor_total: 100 };
  const at = { id: 'at-av1', agendamento_id: 'av1', pet_id: 'pet1', data: '2026-11-01', data_pagamento: '2026-11-01', valor: 40, forma_pagamento: 'Pix' };
  const extras = [
    { id: 'av-ex-pago', agendamento_id: 'av1', pet_id: 'pet1', nome_servico: 'Pago', valor: 10, pagamento_status: 'Pago', forma_pagamento: 'Pix', data_pagamento: '2026-11-01' },
    { id: 'av-ex-pendente', agendamento_id: 'av1', pet_id: 'pet1', nome_servico: 'Pendente', valor: 20, pagamento_status: 'Pendente', forma_pagamento: null, data_pagamento: null },
    { id: 'av-ex-cancelado', agendamento_id: 'av1', pet_id: 'pet1', nome_servico: 'Cancelado', valor: 30, pagamento_status: 'Cancelado', forma_pagamento: null, data_pagamento: null },
  ];
  const resultado = relatorio({ agendamentos: [avulso], atendimentos: [at], extras });
  assert.equal(resultado.outrasPendencias.length, 1);
  assert.equal(resultado.outrasPendencias[0].valor, 80);
});
test('Pagamentos gera uma única cobrança quando há atendimentos avulsos duplicados', () => {
  const avulso = { ...banho, plano: 'Avulso', ciclo: null, pagamento_status: 'Pendente', valor_total: 100 };
  const atendimentosDuplicados = [
    { id: 'at-pendente-1', agendamento_id: 'ag1', pet_id: 'pet1', data: '2026-11-01', valor: 100, forma_pagamento: null },
    { id: 'at-pendente-2', agendamento_id: 'ag1', pet_id: 'pet1', data: '2026-11-01', valor: 100, forma_pagamento: null },
  ];
  const linhas = linhasPagamentos({ agendamentos: [avulso], atendimentos: atendimentosDuplicados });
  const cobrancas = linhas.filter(l => l.chave.startsWith('avulso-'));
  assert.equal(cobrancas.length, 1);
  assert.equal(cobrancas[0].situacao, 'conferir');
});

const agendaSource = fs.readFileSync(path.resolve(__dirname, '../app/agenda/page.tsx'), 'utf8');
const agendaAst = ts.createSourceFile('page.tsx', agendaSource, ts.ScriptTarget.Latest, true, ts.ScriptKind.TSX);
const agendaPage = agendaAst.statements.find(n => ts.isFunctionDeclaration(n) && n.name?.text === 'AgendaPage');
const agendaPrefix = ts.transpileModule(agendaSource.slice(0, agendaPage.getStart(agendaAst)), { compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2019 } }).outputText;
function imprimir(funcao, args) {
  const executar = new Function('require', 'exports', 'args', agendaPrefix + '\nlet saida; documentoComprovante = (html, titulo) => { saida = { html, titulo }; };\n' + funcao + '(...args); return saida;');
  return executar(requireSeguro, {}, args);
}
const itemImpresso = { petNome: 'Pet de teste', servicoNome: 'Banho', identificacao: '1º banho', valor: 200, pago: false, recebido: 40, credito: 50, saldo: 110, texto: 'PARCIAL', forma: 'Pix', plano: true, tipoPlano: 'Mensal', ciclo: 2, petId: 'pet1', extras: [] };
test('impressão conjunta separa crédito de caixa e conta o ciclo uma vez', () => {
  const { html } = imprimir('imprimirComprovanteGrupo', ['Tutor de teste', '2026-11-01', '08:30', [itemImpresso, itemImpresso]]);
  assert.match(html, /VALORES JÁ PAGOS[\s\S]*?40,00/);
  assert.match(html, /CRÉDITO AVULSO REGISTRADO[\s\S]*?50,00/);
  assert.match(html, /TOTAL PENDENTE[\s\S]*?110,00/);
  assert.match(html, /TOTAL GERAL[\s\S]*?200,00/);
});
test('impressão conjunta inclui extras de outros banhos do ciclo uma vez e mostra pagamento parcial', () => {
  const extra = { id: 'extra-outro-dia', agendamento_id: 'banho-outro-dia', nome_servico: 'Hidratação',
    valor: 15, pagamento_status: 'Pendente' };
  const item = { ...itemImpresso, extras: [extra] };
  const { html } = imprimir('imprimirComprovanteGrupo', ['Tutor', '2026-11-01', '08:30', [item, item]]);
  assert.equal((html.match(/Hidratação/g) || []).length, 1);
  assert.match(html, /TOTAL GERAL[\s\S]*?215,00/);
  assert.match(html, /TOTAL PENDENTE[\s\S]*?125,00/);
  assert.match(html, /PARCIAL.*Pix/);
});

test('fechamento usa o dia de Brasília para a parcela e mantém o dia do atendimento', () => {
  const resultado = relatorio({
    conversoes: [conversao],
    parcelas: [{ id: 'p1', conversao_id: conversao.id, valor: 30, forma_pagamento: 'Pix',
      data_pagamento: '2026-12-01T01:30:00Z' }],
    atendimentos: [{ id: 't1', pet_id: 'pet1', data: '2026-12-01', forma_pagamento: null, valor: 100 }],
  });
  assert.equal(resultado.receitas.find(r => r.id === 'parcela-p1').data, '2026-11-30');
  assert.equal(resultado.linhas.find(r => r.id === 't1').data, '2026-12-01');
});
test('marca legada de pago não vira dinheiro confirmado na impressão', () => {
  const { html } = imprimir('imprimirComprovanteGrupo', ['Tutor', '2026-11-01', '08:30', [{ ...itemImpresso, pago: false, texto: 'A CONFERIR', recebido: 0, credito: 0, saldo: null }]]);
  assert.match(html, /VALORES JÁ PAGOS[\s\S]*?0,00/);
  assert.match(html, /TOTAL GERAL[\s\S]*?A CONFERIR/);
});
test('impressão individual mostra saldo e extras separadamente e escapa identificação', () => {
  const { html } = imprimir('imprimirComprovante', [{ ...banho, horario: '08:30', petNome: '<Pet>', tutorNome: 'Tutor' }, 'Banho', { ...itemImpresso, recebido: 60 }, [{ id: 'e1', valor: 20, pagamento_status: 'Pago', forma_pagamento: 'Pix', data_pagamento: '2026-11-01', nome_servico: 'Extra' }, { id: 'e2', valor: 30, pagamento_status: 'Pendente', nome_servico: 'Outro' }]]);
  assert.match(html, /&lt;Pet&gt;/);
  assert.match(html, /SALDO TOTAL[\s\S]*?110,00/);
  assert.match(html, /EXTRAS RECEBIDOS[\s\S]*?20,00/);
  assert.match(html, /EXTRAS PENDENTES[\s\S]*?30,00/);
});
test('impressão não trata status Pago sem forma como recebimento confirmado', () => {
  const { html } = imprimir('imprimirComprovante', [{ ...banho, valor_total: 120, horario: '08:30', petNome: 'Pet', tutorNome: 'Tutor' }, 'Banho', { valor: 160, recebido: 0, credito: 0, saldo: 160, pago: false, texto: 'PENDENTE' }, [{ id: 'e40', valor: 40, pagamento_status: 'Pago', nome_servico: 'Adicional' }]]);
  assert.match(html, /TOTAL DO CICLO COM EXTRAS[\s\S]*?160,00/);
  assert.match(html, /Extra: Adicional \(A confirmar\)[\s\S]*?40,00/);
  assert.match(html, /EXTRAS RECEBIDOS[\s\S]*?0,00/);
  assert.match(html, /EXTRAS PENDENTES[\s\S]*?40,00/);
  assert.match(html, /SALDO TOTAL[\s\S]*?160,00/);
});

const paginacaoFile = path.resolve(__dirname, '../lib/paginacao.ts');
const paginacaoModule = new Module(paginacaoFile, module);
paginacaoModule._compile(ts.transpileModule(fs.readFileSync(paginacaoFile, 'utf8'), { compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2019 } }).outputText, paginacaoFile);
test('paginação lê mais de mil registros sem omitir o último lote', async () => {
  const registros = Array.from({ length: 1201 }, (_, id) => ({ id }));
  const chamadas = [];
  const resultado = await paginacaoModule.exports.paginar(async (inicio, fim) => { chamadas.push([inicio, fim]); return { data: registros.slice(inicio, fim + 1), error: null }; }, 'Teste');
  assert.equal(resultado.data.length, 1201);
  assert.equal(resultado.data[1200].id, 1200);
  assert.deepEqual(chamadas, [[0, 499], [500, 999], [1000, 1499]]);
});
test('falha no segundo lote não retorna dados parciais como completos', async () => {
  await assert.rejects(paginacaoModule.exports.paginar(async inicio => inicio === 0 ? { data: Array(500).fill({}), error: null } : { data: null, error: { message: 'Falha simulada' } }, 'Agenda'), /Agenda: Falha simulada/);
});

const registerDeclaration = paymentsFunction.body.statements.find(n => ts.isFunctionDeclaration(n) && n.name?.text === 'registrarPagamento');
const paymentsRegisterJs = ts.transpileModule(paymentsSource.slice(0, paymentsFunction.getStart(paymentsAst)) + '\nconst executarRegistro = ' + registerDeclaration.getText(paymentsAst) + ';', { compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2019 } }).outputText;
async function registrarAvulsoTeste(valorRecebido) {
  const chamadas = []; const erros = [];
  const supabaseMock = { async rpc(nome, argumentos) {
    chamadas.push({ nome, argumentos });
    return { data: 'at1', error: null };
  } };
  const contexto = { selecionado: { chave: 'avulso-at1', tipo: 'avulso', atendimentoId: 'at1', valor: 100 }, salvando: false, gravacaoEmAndamento: { current: false }, incluirPrincipal: true, extrasSelecionados: [], valor: String(valorRecebido), forma: 'Pix', dataPagamento: '2026-01-01', pagamentos: [], alertasConversoes: [], regularizando: false, window: { confirm: () => true }, setErroModal: m => erros.push(m), setSalvando() {}, setSelecionado() {}, setAviso() {}, setAba() {}, carregar: async () => {} };
  const executar = new Function('require', 'exports', ...Object.keys(contexto), paymentsRegisterJs + '\nreturn executarRegistro();');
  await executar(name => name === '@/lib/supabase' ? { supabase: supabaseMock } : requireSeguro(name), {}, ...Object.values(contexto));
  return { chamadas, erros };
}
async function registrarPlanoEExtraTeste(falharExtras = false) {
  const chamadas = []; const erros = []; const avisos = []; const confirmacoes = []; let recarregamentos = 0;
  const supabaseMock = { async rpc(nome, argumentos) {
    chamadas.push({ nome, argumentos });
    if (falharExtras && nome === 'receber_extras_agrominas') return { data: null, error: { message: 'Falha simulada na RPC de extras.' } };
    return { data: nome === 'registrar_pagamento_plano_agrominas' ? 'pg-plano-1' : 1, error: null };
  } };
  const contexto = {
    selecionado: { chave: 'plano-pet1::2', tipo: 'plano', petId: 'pet1', pet: 'Pérola', tutor: 'Tutor', titulo: 'Plano · Ciclo 2', ciclo: 2, valor: 120, extras: [{ id: 'ex-40', valor: 40 }] },
    salvando: false, gravacaoEmAndamento: { current: false }, incluirPrincipal: true, extrasSelecionados: ['ex-40'], valor: '120', forma: 'Pix', dataPagamento: new Date().toISOString().slice(0, 10), pagamentos: [], alertasConversoes: [], regularizando: false,
    window: { confirm: mensagem => { confirmacoes.push(mensagem); return true; } }, setErroModal: mensagem => erros.push(mensagem), setSalvando() {}, setSelecionado() {}, setAviso: mensagem => avisos.push(mensagem), setAba() {}, carregar: async () => { recarregamentos++; },
  };
  const executar = new Function('require', 'exports', ...Object.keys(contexto), paymentsRegisterJs + '\nreturn executarRegistro();');
  await executar(name => name === '@/lib/supabase' ? { supabase: supabaseMock } : requireSeguro(name), {}, ...Object.values(contexto));
  return { chamadas, erros, avisos, confirmacoes, recarregamentos };
}
test('Registrar pagamento confirma plano e extra juntos por R$ 160, sem duplicar receita', async () => {
  const resultado = await registrarPlanoEExtraTeste();
  assert.deepEqual(resultado.erros.filter(Boolean), []);
  assert.match(resultado.confirmacoes[0], /R\$[\s\u00a0]160,00/);
  assert.equal(resultado.chamadas.length, 2);
  assert.equal(resultado.chamadas[0].nome, 'registrar_pagamento_plano_agrominas');
  assert.equal(resultado.chamadas[0].argumentos.p_valor, 120);
  assert.equal(resultado.chamadas[1].nome, 'receber_extras_agrominas');
  assert.deepEqual(resultado.chamadas[1].argumentos.p_ids, ['ex-40']);
  const ag = { ...banho, valor_total: 120, status: 'Concluído', pagamento_status: 'Pendente' };
  const recebido = relatorio({
    agendamentos: [ag],
    pagamentosPlanos: [{ id: 'pg-plano-1', pet_id: 'pet1', ciclo: 2, valor: 120, forma_pagamento: 'Pix', data_pagamento: '2026-11-17' }],
    extras: [{ id: 'ex-40', agendamento_id: 'ag1', pet_id: 'pet1', nome_servico: 'Adicional', valor: 40, pagamento_status: 'Pago', forma_pagamento: 'Pix', data_pagamento: '2026-11-17' }],
  });
  assert.equal(recebido.pendentes.length, 0);
  assert.equal(recebido.receitas.reduce((total, receita) => total + receita.valor, 0), 160);
});
test('falha de extras após plano salvo avisa, atualiza e não repete recebimentos automaticamente', async () => {
  const resultado = await registrarPlanoEExtraTeste(true);
  assert.deepEqual(resultado.erros.filter(Boolean), []);
  assert.equal(resultado.chamadas.length, 2);
  assert.equal(resultado.chamadas.filter(chamada => chamada.nome === 'registrar_pagamento_plano_agrominas').length, 1);
  assert.equal(resultado.chamadas.filter(chamada => chamada.nome === 'receber_extras_agrominas').length, 1);
  assert.equal(resultado.recarregamentos, 1);
  assert.match(resultado.avisos[0], /pagamento principal já foi salvo/);
  assert.match(resultado.avisos[0], /Confira os registros atualizados/);
});
test('fluxo real de avulso bloqueia parcial antes de qualquer chamada ao banco', async () => {
  const resultado = await registrarAvulsoTeste(40);
  assert.equal(resultado.chamadas.length, 0);
  assert.match(resultado.erros[0], /transacional/);
});
test('fluxo real de quitação avulsa não sobrescreve valor original', async () => {
  const resultado = await registrarAvulsoTeste(100);
  assert.deepEqual(resultado.erros.filter(Boolean), []);
  assert.deepEqual(resultado.chamadas, [{
    nome: 'registrar_pagamento_avulso_agrominas',
    argumentos: { p_atendimento_id: 'at1', p_valor: 100, p_forma: 'Pix', p_data: '2026-01-01' },
  }]);
});
