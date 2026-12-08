const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const ts = require('typescript');
const Module = require('node:module');
function carregar(nome) {
  const filename = path.resolve(__dirname, `../lib/${nome}.ts`);
  const loaded = new Module(filename, module);
  loaded._compile(ts.transpileModule(fs.readFileSync(filename, 'utf8'), {
    compilerOptions: { module: ts.ModuleKind.CommonJS, target: ts.ScriptTarget.ES2019 },
  }).outputText, filename);
  return loaded.exports;
}
const { associarDadosAgenda, confirmarLeituraAgenda, CAMPOS_PETS_AGENDA } = carregar('agenda-dados');
const { paginar } = carregar('paginacao');
const clientes = [{ id: 'c1', nome: 'Ana', whatsapp: '123', telefone: null }];
const pets = [
  { id: 'p1', nome: 'Mel', cliente_id: 'c1', sexo: null, raca: ' Poodle ' },
  { id: 'p2', nome: 'Mel', cliente_id: 'c1', sexo: null, raca: null },
];
test('SELECT usa o campo real com alias e identificador Unicode delimitado', () => {
  assert.equal(CAMPOS_PETS_AGENDA, 'id, nome, cliente_id, sexo, raca:"raça"');
});
test('associa por ID mesmo com nomes iguais, preservando raça, valores e status sem mutações', () => {
  const agendamentos = [{ pet_id: 'p2', valor_total: 180, status: 'Concluído', ciclo: 2 }, { pet_id: 'p1' }];
  const antes = JSON.stringify({ clientes, pets, agendamentos });
  const resultado = associarDadosAgenda(clientes, pets, agendamentos);
  assert.equal(resultado.petsFormatados[0].raca, 'Poodle');
  assert.equal(resultado.petsFormatados[1].raca, null);
  assert.deepEqual(resultado.agendamentosFormatados[0], {
    ...agendamentos[0], petNome: 'Mel', tutorNome: 'Ana', whatsapp: '123',
  });
  assert.equal(JSON.stringify({ clientes, pets, agendamentos }), antes);
});
test('raça vazia não remove nome ou tutor e telefone serve de contato alternativo', () => {
  const resultado = associarDadosAgenda([{ ...clientes[0], whatsapp: null, telefone: '456' }],
    [{ ...pets[0], raca: '  ' }], [{ pet_id: 'p1' }]);
  assert.equal(resultado.petsFormatados[0].raca, null);
  assert.equal(resultado.agendamentosFormatados[0].petNome, 'Mel');
  assert.equal(resultado.agendamentosFormatados[0].tutorNome, 'Ana');
  assert.equal(resultado.agendamentosFormatados[0].whatsapp, '456');
});
test('falha de consulta ou resposta não confirmada não vira lista vazia silenciosa', () => {
  for (const entidade of ['clientes', 'pets', 'agendamentos', 'pagamentos']) {
    assert.throws(() => confirmarLeituraAgenda({ data: null, error: { message: 'segredo técnico' } }, entidade),
      erro => erro.message.includes(entidade) && !erro.message.includes('segredo técnico'));
  }
  assert.throws(() => confirmarLeituraAgenda({ data: null, error: null }, 'pets'));
  assert.doesNotThrow(() => confirmarLeituraAgenda({ data: [], error: null }, 'pets'));
});
test('pet ou tutor invisível por RLS/ausente bloqueia montagem enganosa', () => {
  assert.throws(() => associarDadosAgenda([], pets, []), /permissões/);
  assert.throws(() => associarDadosAgenda(clientes, [], [{ pet_id: 'p1' }]), /pet não pôde/);
});
test('paginação inclui pets além da primeira página e rejeita falhas intermediárias', async () => {
  const registros = Array.from({ length: 1005 }, (_, id) => ({ id }));
  const resultado = await paginar(async (inicio, fim) => ({ data: registros.slice(inicio, fim + 1), error: null }), 'pets');
  assert.equal(resultado.data.length, 1005);
  await assert.rejects(paginar(async inicio => inicio === 0
    ? { data: registros.slice(0, 500), error: null }
    : { data: null, error: { message: 'falha' } }, 'pets'), /pets: falha/);
});

test('abrir a Agenda executa somente leituras no carregamento', () => {
  const fonte = fs.readFileSync(path.resolve(__dirname, '../app/agenda/page.tsx'), 'utf8');
  const ast = ts.createSourceFile('agenda.tsx', fonte, ts.ScriptTarget.Latest, true, ts.ScriptKind.TSX);
  const pagina = ast.statements.find(no => ts.isFunctionDeclaration(no) && no.name?.text === 'AgendaPage');
  const carregar = pagina.body.statements.find(no => ts.isFunctionDeclaration(no) && no.name?.text === 'carregarDados');
  const chamadas = [];
  function visitar(no) {
    if (ts.isCallExpression(no) && ts.isPropertyAccessExpression(no.expression)) chamadas.push(no.expression.name.text);
    ts.forEachChild(no, visitar);
  }
  visitar(carregar);
  assert.equal(chamadas.some(nome => ['insert', 'update', 'upsert', 'delete', 'rpc'].includes(nome)), false);
  assert.ok(chamadas.includes('select'));
});
