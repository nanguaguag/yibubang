// 本地故障注入。沿用项目测试夹具，内存数据库，无外部服务。
// fixture 所在模块还会自动运行原有的 Node 测试。
import { readFileSync } from 'node:fs';
import { createRequire } from 'node:module';
import assert from 'node:assert/strict';
import { fixture } from '../../../backend/test/sync_v2_test.mjs';

const source = new URL('../../../backend/src/sync_v2.ts', import.meta.url);
const ts = createRequire(source)('typescript');
const js = ts.transpileModule(readFileSync(source, 'utf8'), {
  compilerOptions: { module: ts.ModuleKind.ES2022, target: ts.ScriptTarget.ES2022 },
}).outputText;
const { pushMutations, pullChanges } = await import('data:text/javascript;base64,' + Buffer.from(js).toString('base64'));

for (const [failAt, replaySize] of [[0, 500], [1, 500], [2, 500], [2, 150], [4, 150]]) {
  const { db, sqlite } = fixture();
  try {
    // 先完成 schema 初始化，随后只统计业务批次。
    await pushMutations(db, 'u', 'd', [], 0);
    const batch = db.batch.bind(db);
    const sizes = [];
    db.batch = async statements => {
      assert.ok(statements.length <= 200);
      sizes.push(statements.length);
      if (sizes.length === failAt) throw Error('fixture: interrupted batch');
      return batch(statements);
    };
    const input = Array.from({length: 500}, (_, i) => ({
      id: 'r' + i, seq: i + 1, stream: 'a'.repeat(32),
      kind: i % 2 ? 'activity' : 'question',
      payload: i % 2 ? {timestamp: 1, is_right: '1', question_id: 'r' + (i - 1)}
                     : {status: 1, user_answer: 'A'},
    }));
    if (failAt) {
      await assert.rejects(pushMutations(db, 'u', 'd', input, 1), /interrupted batch/);
    }
    // 同批重传和客户端 HTTP 500 后缩至 150 条两种策略。
    const ack = [];
    for (let start = 0; start < input.length; start += replaySize) {
      const chunk = input.slice(start, start + replaySize);
      ack.push(...await pushMutations(db, 'u', 'd', chunk, 2));
    }
    const page = await pullChanges(db, 'u', 0);
    const pulled = page.pull_questions.length + page.pull_activities.length;
    const counts = sqlite.prepare(`
      SELECT (SELECT count(*) FROM sync_mutations WHERE applied=1) AS marked,
             (SELECT count(*) FROM sync_questions) AS questions,
             (SELECT count(*) FROM sync_activities) AS activities,
             (SELECT count(*) FROM sync_changes) AS changes
    `).get();
    console.log(JSON.stringify({failAt, replaySize, sizes, ack: ack.length, pulled, ...counts}));
    assert.deepEqual(ack, input.map(m => m.seq));
    assert.equal(page.has_more, false);
    assert.equal(pulled, counts.changes);
    assert.equal(counts.marked, 500);
    assert.equal(counts.changes, 500);
  } finally {
    sqlite.close();
  }
}
