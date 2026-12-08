const assert = require('node:assert/strict');
const { test } = require('node:test');
const fs = require('node:fs');
const Module = require('node:module');
const ts = require('typescript');

function carregarModulo(caminho, dependencias = {}) {
  const arquivo = require.resolve(caminho);
  const modulo = new Module(arquivo, module);
  modulo.require = nome => dependencias[nome] ?? require(nome);
  modulo._compile(ts.transpileModule(fs.readFileSync(arquivo, 'utf8'), {
    compilerOptions: { module: ts.ModuleKind.CommonJS },
  }).outputText, arquivo);
  return modulo.exports;
}

const { resumirCiclo, valorMonetarioCadastro } = carregarModulo('../lib/financeiro.ts', {
  './conferencia-financeira': carregarModulo('../lib/conferencia-financeira.ts'),
});

const banho = { pet_id: 'pet', ciclo: 2, pagamento_status: 'Pendente' };
const historico = { ...banho, status: 'Concluído', valor_total: 180 };
const pendente = { ...banho, status: 'Agendado', valor_total: 160.5 };
const comReajuste = [
  { ...historico, reajuste_ciclo: { valor_ciclo: 160.5, valor_banho: 180 } },
  { ...pendente, reajuste_ciclo: { valor_ciclo: 160.5, valor_banho: 160.5 } },
];

test('a cobrança usa o novo valor autorizado, inclusive quando ele é menor que o histórico', () => {
  const extra = { valor: 15, pagamento_status: 'Pendente' };
  const resumo = resumirCiclo(comReajuste, [], [], [], [extra]);
  assert.equal(resumo.estado, 'pendente');
  assert.equal(resumo.saldo, 175.5);
  assert.equal(resumo.pendenteExtras, 15);
  const pago = resumirCiclo(comReajuste, [{ pet_id: 'pet', ciclo: 2, valor: 160.5 }], [], []);
  assert.equal(pago.estado, 'pago');
  assert.equal(pago.saldo, 0);
});

test('a autorização só cobre os valores registrados para cada banho', () => {
  const divergencias = [
    [historico, pendente],
    [comReajuste[0], pendente],
    [{ ...comReajuste[0], valor_total: 160.5 }, comReajuste[1]],
    [comReajuste[0], { ...comReajuste[1], reajuste_ciclo: { valor_ciclo: 200, valor_banho: 160.5 } }],
  ];
  for (const grupo of divergencias) {
    const resumo = resumirCiclo(grupo, [], [], []);
    assert.equal(resumo.estado, 'conferir');
    assert.equal(resumo.saldo, null);
  }
});

test('o cadastro preserva decimais do banco e aceita a notação brasileira', () => {
  for (const valor of ['120.50', '120,50', '120.5']) assert.equal(valorMonetarioCadastro(valor), 120.5);
  assert.equal(valorMonetarioCadastro('1.234,56'), 1234.56);
  assert.equal(valorMonetarioCadastro('R$ 1.234,56'), 1234.56);
  assert.equal(valorMonetarioCadastro('1.234'), 1234);
  assert.ok(Number.isNaN(valorMonetarioCadastro('120,500')));
  assert.ok(Number.isNaN(valorMonetarioCadastro('120abc')));
});
