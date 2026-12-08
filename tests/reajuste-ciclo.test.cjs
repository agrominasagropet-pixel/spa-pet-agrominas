const assert = require('node:assert/strict');
const { test } = require('node:test');
const fs = require('node:fs');
const Module = require('node:module');
const ts = require('typescript');
const vm = require('node:vm');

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

test('salvar o preço do ciclo em andamento aceita uma data inicial anterior', async () => {
  const fonte = fs.readFileSync(require.resolve('../app/clientes-pets/page.tsx'), 'utf8');
  const trecho = fonte.slice(fonte.indexOf('  async function atualizarClienteExistente()'),
    fonte.indexOf('  async function salvarCliente()'));
  const original = {
    id: 'pet', nome: 'Pet', observacoes: '',
    servicos: { frequencia: 'Mensal', dataInicio: '2026-01-01', valorTotal: '140' },
  };
  const pet = { ...original, servicos: { ...original.servicos, valorTotal: '150' } };
  const chamadas = [];
  const supabase = {
    from: tabela => ({
      select: () => ({
        eq: () => tabela === 'pets'
          ? { single: async () => ({ data: { frequencia: 'Mensal' } }) }
          : Promise.resolve({ data: [{ plano: 'Mensal', ciclo: 1 }] }),
      }),
      update: () => ({ eq: async () => ({ error: null }) }),
    }),
    rpc: async (nome, args) => {
      chamadas.push([nome, args.p_valor_anterior, args.p_dados.valor_total]);
      return { data: { atualizados: 1 } };
    },
  };
  const contexto = {
    supabase, pets: [pet], clientes: [{ id: 'cliente', pets: [original] }], clienteEditandoId: 'cliente',
    modoInicioPlano: {}, reaplicarValores: [], valorNumerico: valorMonetarioCadastro,
    hojeISO: () => '2026-12-08', mensagemReajuste: (_, resultado) => String(resultado.atualizados),
    nomeCliente: 'Tutor', cpf: '', contato: '', cep: '', endereco: '', numero: '', bairro: '',
    observacoesCliente: '',
  };
  await vm.runInNewContext(ts.transpileModule(trecho, {
    compilerOptions: { target: ts.ScriptTarget.ES2020 },
  }).outputText + '\natualizarClienteExistente()', contexto);
  assert.deepEqual(chamadas, [['salvar_reajuste_pet_v2_agrominas', 140, 150]]);
});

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
