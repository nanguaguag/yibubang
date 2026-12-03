import test from 'node:test';
import assert from 'node:assert/strict';
import { DatabaseSync } from 'node:sqlite';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { pushMutations, pullChanges } from '../src/sync_v2.ts';

const __dirname = path.dirname(fileURLToPath(import.meta.url));

function createTestDatabase() {
  const db = new DatabaseSync(':memory:');
  const schemaPath = path.join(__dirname, '..', 'schema.sql');
  const schema = fs.readFileSync(schemaPath, 'utf8');
  db.exec(schema);

  const wrapper = {
    prepare(sql) {
      const stmt = db.prepare(sql);
      return {
        bind(...args) {
          return {
            async all() {
              const results = stmt.all(...args);
              return { results };
            },
            async first() {
              return stmt.get(...args);
            },
            async run() {
              return stmt.run(...args);
            }
          };
        }
      };
    },
    async batch(statements) {
      db.exec('BEGIN');
      try {
        for (const s of statements) {
          if (s.run) await s.run();
        }
        db.exec('COMMIT');
      } catch (err) {
        db.exec('ROLLBACK');
        throw err;
      }
    }
  };
  return { db, wrapper };
}

test('D1 增量扩展：卡片、记忆曲线与复习计划成功 push 并通过 pullChanges 拉取', async () => {
  const { wrapper } = createTestDatabase();
  const userId = 'u_test_ext';
  const deviceId = 'd_device_1';
  const stream = '0123456789abcdef0123456789abcdef';
  const now = Date.now();

  const mutations = [
    {
      seq: 1,
      stream,
      kind: 'flashcard',
      id: 'fc_001',
      payload: {
        title: '测试卡片',
        front: '正面题干',
        back: '反面解析',
        question_id: 'q_123',
        tags: '生理,核心',
        created_at: now,
        updated_at: now,
      }
    },
    {
      seq: 2,
      stream,
      kind: 'spaced_item',
      id: 'fc_001',
      payload: {
        plan_id: 'plan_main',
        item_type: 'flashcard',
        state: 2,
        reps: 2,
        lapses: 1,
        interval: 6,
        ease_factor: 2.35,
        due_date: now + 86400000,
        last_review_at: now,
        last_rating: 3,
        extra: JSON.stringify({ fsrs_history: [] }),
        updated_at: now,
      }
    },
    {
      seq: 3,
      stream,
      kind: 'review_plan',
      id: 'plan_main',
      payload: {
        name: '期末冲刺计划',
        target_type: 'subject',
        bank_id: 'dental_final',
        identity_id: '20301',
        subject_id: '201',
        daily_new_target: 30,
        daily_review_limit: 80,
        source_types: 'wrong,collected',
        covered_subjects: '201,202',
        is_active: 1,
        created_at: now,
        updated_at: now,
      }
    }
  ];

  const accepted = await pushMutations(wrapper, userId, deviceId, mutations, now);
  assert.deepEqual(accepted, [1, 2, 3]);

  // 从 0 游标拉取变更
  const page = await pullChanges(wrapper, userId, 0);
  assert.equal(page.pull_flashcards.length, 1);
  assert.equal(page.pull_flashcards[0].id, 'fc_001');
  assert.equal(page.pull_flashcards[0].title, '测试卡片');

  assert.equal(page.pull_spaced_items.length, 1);
  const pulledItem = page.pull_spaced_items[0];
  assert.equal(pulledItem.item_id, 'fc_001');
  assert.equal(pulledItem.item_type, 'flashcard');
  assert.equal(pulledItem.reps, 2);
  assert.equal(pulledItem.interval, 6);
  assert.equal(pulledItem.ease_factor, 2.35);
  assert.equal(pulledItem.last_rating, 3);
  assert.equal('step' in pulledItem, false);
  assert.equal('difficulty' in pulledItem, false);
  assert.equal('stability' in pulledItem, false);
  assert.equal('updated_at' in pulledItem, false);

  assert.equal(page.pull_review_plans.length, 1);
  const pulledPlan = page.pull_review_plans[0];
  assert.equal(pulledPlan.id, 'plan_main');
  assert.equal(pulledPlan.target_type, 'subject');
  assert.equal(pulledPlan.identity_id, '20301');
  assert.equal(pulledPlan.subject_id, '201');
  assert.equal(pulledPlan.is_active, 1);
  assert.equal(pulledPlan.daily_new_target, 30);
});

test('D1 历史旧表运行时幂等迁移：补齐 sync_spaced_items 与 sync_review_plans 缺失列并规范化历史 item_type', async () => {
  const { db, wrapper } = createTestDatabase();
  // 模拟线上存量旧版 sync_spaced_items / sync_review_plans 表结构
  db.exec(`
    DROP TABLE sync_spaced_items;
    CREATE TABLE sync_spaced_items (
      user_id TEXT NOT NULL,
      item_id TEXT NOT NULL,
      plan_id TEXT NOT NULL DEFAULT '',
      item_type INTEGER NOT NULL DEFAULT 0,
      state INTEGER NOT NULL DEFAULT 0,
      step INTEGER NOT NULL DEFAULT 0,
      reps INTEGER NOT NULL DEFAULT 0,
      lapses INTEGER NOT NULL DEFAULT 0,
      difficulty REAL NOT NULL DEFAULT 0,
      stability REAL NOT NULL DEFAULT 0,
      due_date INTEGER NOT NULL DEFAULT 0,
      last_review_at INTEGER NOT NULL DEFAULT 0,
      extra TEXT,
      updated_at INTEGER NOT NULL DEFAULT 0,
      PRIMARY KEY (user_id, item_id)
    );
    CREATE TRIGGER sync_spaced_item_insert AFTER INSERT ON sync_spaced_items BEGIN
      INSERT INTO sync_changes(user_id,kind,entity_id) VALUES(NEW.user_id,'spaced_item',NEW.item_id);
    END;
    CREATE TRIGGER sync_spaced_item_update AFTER UPDATE ON sync_spaced_items BEGIN
      INSERT INTO sync_changes(user_id,kind,entity_id) VALUES(NEW.user_id,'spaced_item',NEW.item_id);
    END;
    DROP TABLE sync_review_plans;
    CREATE TABLE sync_review_plans (
      user_id TEXT NOT NULL,
      id TEXT NOT NULL,
      name TEXT NOT NULL,
      bank_id TEXT,
      daily_new_target INTEGER NOT NULL DEFAULT 20,
      daily_review_limit INTEGER NOT NULL DEFAULT 50,
      source_types TEXT NOT NULL DEFAULT '["wrong","collected","note"]',
      covered_subjects TEXT NOT NULL DEFAULT '[]',
      created_at INTEGER NOT NULL,
      updated_at INTEGER NOT NULL,
      PRIMARY KEY (user_id, id)
    );
    CREATE TRIGGER sync_review_plan_insert AFTER INSERT ON sync_review_plans BEGIN
      INSERT INTO sync_changes(user_id,kind,entity_id) VALUES(NEW.user_id,'review_plan',NEW.id);
    END;
    CREATE TRIGGER sync_review_plan_update AFTER UPDATE ON sync_review_plans BEGIN
      INSERT INTO sync_changes(user_id,kind,entity_id) VALUES(NEW.user_id,'review_plan',NEW.id);
    END;
  `);

  const userId = 'u_legacy_d1';
  const deviceId = 'd_legacy';
  const stream = '11112222333344445555666677778888';
  const now = Date.now();

  const accepted = await pushMutations(wrapper, userId, deviceId, [
    {
      seq: 1,
      stream,
      kind: 'spaced_item',
      id: 'q_legacy_1',
      payload: {
        plan_id: 'plan_legacy',
        item_type: 'flashcard',
        state: 2,
        reps: 5,
        lapses: 0,
        interval: 12,
        ease_factor: 2.6,
        due_date: now + 86400000,
        last_review_at: now,
        last_rating: 4,
      },
    },
    {
      seq: 2,
      stream,
      kind: 'review_plan',
      id: 'plan_legacy',
      payload: {
        name: '迁移计划',
        target_type: 'bank',
        bank_id: 'clinical_final',
        identity_id: '101',
        subject_id: '102',
        is_active: 1,
        created_at: now,
        updated_at: now,
      },
    },
  ], now);
  assert.deepEqual(accepted, [1, 2]);

  const page = await pullChanges(wrapper, userId, 0);
  assert.equal(page.pull_spaced_items.length, 1);
  assert.equal(page.pull_spaced_items[0].item_type, 'flashcard');
  assert.equal(page.pull_spaced_items[0].interval, 12);
  assert.equal(page.pull_spaced_items[0].ease_factor, 2.6);
  assert.equal(page.pull_spaced_items[0].last_rating, 4);
  assert.equal('step' in page.pull_spaced_items[0], false);
  assert.equal(page.pull_review_plans.length, 1);
  assert.equal(page.pull_review_plans[0].target_type, 'bank');
  assert.equal(page.pull_review_plans[0].identity_id, '101');
});

test('D1 增量扩展：笔记 (note / note_delete) 与主观题自评状态双向同步与防复活', async () => {
  const { wrapper } = createTestDatabase();
  const userId = 'u_test_notes';
  const deviceId = 'd_device_notes';
  const stream = 'abcdef0123456789abcdef0123456789';
  const now = Date.now();

  const accepted = await pushMutations(wrapper, userId, deviceId, [
    {
      seq: 1,
      stream,
      kind: 'question',
      id: 'q_subj_1',
      payload: {
        chapter_id: 'ch_1',
        chapter_parent_id: 'sub_1',
        user_answer: '已掌握',
        status: 1,
        updated_at: now,
      }
    },
    {
      seq: 2,
      stream,
      kind: 'note',
      id: 'local_note_1',
      payload: {
        remote_id: '1346299',
        question_id: 'q_subj_1',
        content: '前馈调节的作用是防止负反馈矫枉过正',
        imgs: JSON.stringify([{ b_img: 'https://img.example/1.jpg', s_img: 'https://img.example/1_s.jpg' }]),
        timestamp: now,
        updated_at: now,
      }
    }
  ], now);
  assert.deepEqual(accepted, [1, 2]);

  let page = await pullChanges(wrapper, userId, 0);
  assert.equal(page.pull_questions.length, 1);
  assert.equal(page.pull_questions[0].user_answer, '已掌握');
  assert.equal(page.pull_questions[0].status, 1);
  assert.equal(page.pull_notes.length, 1);
  assert.equal(page.pull_notes[0].id, 'local_note_1');
  assert.equal(page.pull_notes[0].remote_id, '1346299');
  assert.equal(page.pull_notes[0].content, '前馈调节的作用是防止负反馈矫枉过正');

  // 删除笔记
  await pushMutations(wrapper, userId, deviceId, [
    {
      seq: 3,
      stream,
      kind: 'note_delete',
      id: 'local_note_1',
      payload: {}
    }
  ], now + 20);

  page = await pullChanges(wrapper, userId, 0);
  assert.equal(page.pull_notes.length, 0);
  assert.deepEqual(page.pull_deleted_notes, ['local_note_1']);
});

test('D1 增量扩展：卡片删除墓碑防复活', async () => {
  const { wrapper } = createTestDatabase();
  const userId = 'u_test_del';
  const deviceId = 'd_device_del';
  const stream = 'fedcba9876543210fedcba9876543210';
  const now = Date.now();

  await pushMutations(wrapper, userId, deviceId, [
    {
      seq: 1,
      stream,
      kind: 'flashcard',
      id: 'fc_del',
      payload: {
        title: '即将删除的卡片',
        front: 'A',
        back: 'B',
        created_at: now,
        updated_at: now,
      }
    }
  ], now);

  // 删除卡片
  await pushMutations(wrapper, userId, deviceId, [
    {
      seq: 2,
      stream,
      kind: 'flashcard_delete',
      id: 'fc_del',
      payload: {}
    }
  ], now + 10);

  const page = await pullChanges(wrapper, userId, 0);
  assert.equal(page.pull_flashcards.length, 0); // 已从投影删除
  assert.deepEqual(page.pull_deleted_flashcards, ['fc_del']); // 墓碑下发
});
