const questionFields = ['chapter_id', 'chapter_parent_id', 'cut_question', 'user_answer', 'status', 'collection'] as const;

interface MutationInput {
  seq: number;
  stream: string;
  id: string;
  kind: 'question' | 'activity' | 'activity_delete' | 'flashcard' | 'flashcard_delete' | 'spaced_item' | 'review_plan' | 'note' | 'note_delete' | 'saved_comment' | 'saved_comment_delete';
  payload: Record<string, any>;
}

function normalizeSpacedItemType(raw: unknown): string {
  if (raw === 'flashcard' || raw === 1 || raw === '1') return 'flashcard';
  if (raw === 'note' || raw === 2 || raw === '2') return 'note';
  if (raw === 'question' || raw === 0 || raw === '0') return 'question';
  if (typeof raw === 'string' && raw.trim().length > 0) return raw.trim();
  return 'question';
}

const ensuredDbs = new WeakSet<D1Database>();
async function ensureNotesSchema(db: D1Database): Promise<void> {
  if (ensuredDbs.has(db)) return;
  await db.batch([
    db.prepare(`CREATE TABLE IF NOT EXISTS sync_notes (
      user_id TEXT NOT NULL,
      id TEXT NOT NULL,
      remote_id TEXT,
      question_id TEXT NOT NULL,
      content TEXT NOT NULL DEFAULT '',
      imgs TEXT NOT NULL DEFAULT '[]',
      timestamp INTEGER NOT NULL DEFAULT 0,
      updated_at INTEGER NOT NULL DEFAULT 0,
      PRIMARY KEY (user_id, id)
    )`).bind(),
    db.prepare(`CREATE INDEX IF NOT EXISTS idx_sync_notes_question ON sync_notes(user_id, question_id)`).bind(),
    db.prepare(`CREATE INDEX IF NOT EXISTS idx_sync_notes_updated ON sync_notes(user_id, updated_at)`).bind(),
    db.prepare(`CREATE TRIGGER IF NOT EXISTS sync_note_insert AFTER INSERT ON sync_notes BEGIN
      INSERT INTO sync_changes(user_id,kind,entity_id) VALUES(NEW.user_id,'note',NEW.id);
    END`).bind(),
    db.prepare(`CREATE TRIGGER IF NOT EXISTS sync_note_update AFTER UPDATE ON sync_notes BEGIN
      INSERT INTO sync_changes(user_id,kind,entity_id) VALUES(NEW.user_id,'note',NEW.id);
    END`).bind(),
    db.prepare(`CREATE TABLE IF NOT EXISTS sync_deleted_notes(user_id TEXT NOT NULL, id TEXT NOT NULL, PRIMARY KEY(user_id, id))`).bind(),
    db.prepare(`CREATE TRIGGER IF NOT EXISTS sync_note_tombstone AFTER INSERT ON sync_deleted_notes BEGIN
      INSERT INTO sync_changes(user_id,kind,entity_id) VALUES(NEW.user_id,'note_delete',NEW.id);
    END`).bind(),
    db.prepare(`CREATE TRIGGER IF NOT EXISTS sync_note_no_resurrection BEFORE INSERT ON sync_notes
      WHEN EXISTS(SELECT 1 FROM sync_deleted_notes WHERE user_id=NEW.user_id AND id=NEW.id)
      BEGIN SELECT RAISE(IGNORE); END`).bind(),
    db.prepare(`CREATE TABLE IF NOT EXISTS sync_saved_comments (
      user_id TEXT NOT NULL,
      id TEXT NOT NULL,
      comment_id TEXT NOT NULL DEFAULT '',
      question_id TEXT NOT NULL,
      category TEXT NOT NULL DEFAULT 'praise',
      author_user_id TEXT NOT NULL DEFAULT '',
      nickname TEXT NOT NULL DEFAULT '',
      avatar TEXT NOT NULL DEFAULT '',
      school TEXT NOT NULL DEFAULT '',
      content TEXT NOT NULL DEFAULT '',
      praise_num INTEGER NOT NULL DEFAULT 0,
      oppose_num INTEGER NOT NULL DEFAULT 0,
      replies INTEGER NOT NULL DEFAULT 0,
      floor_num TEXT NOT NULL DEFAULT '1',
      ctime TEXT NOT NULL DEFAULT '',
      img_watermark TEXT NOT NULL DEFAULT '',
      reply_json TEXT NOT NULL DEFAULT '[]',
      timestamp INTEGER NOT NULL DEFAULT 0,
      updated_at INTEGER NOT NULL DEFAULT 0,
      PRIMARY KEY (user_id, id)
    )`).bind(),
    db.prepare(`CREATE INDEX IF NOT EXISTS idx_sync_saved_comments_q_cat ON sync_saved_comments(user_id, question_id, category)`).bind(),
    db.prepare(`CREATE TRIGGER IF NOT EXISTS sync_saved_comment_insert AFTER INSERT ON sync_saved_comments BEGIN
      INSERT INTO sync_changes(user_id,kind,entity_id) VALUES(NEW.user_id,'saved_comment',NEW.id);
    END`).bind(),
    db.prepare(`CREATE TRIGGER IF NOT EXISTS sync_saved_comment_update AFTER UPDATE ON sync_saved_comments BEGIN
      INSERT INTO sync_changes(user_id,kind,entity_id) VALUES(NEW.user_id,'saved_comment',NEW.id);
    END`).bind(),
    db.prepare(`CREATE TABLE IF NOT EXISTS sync_deleted_saved_comments(user_id TEXT NOT NULL, id TEXT NOT NULL, PRIMARY KEY(user_id, id))`).bind(),
    db.prepare(`CREATE TRIGGER IF NOT EXISTS sync_saved_comment_tombstone AFTER INSERT ON sync_deleted_saved_comments BEGIN
      INSERT INTO sync_changes(user_id,kind,entity_id) VALUES(NEW.user_id,'saved_comment_delete',NEW.id);
    END`).bind(),
    db.prepare(`CREATE TRIGGER IF NOT EXISTS sync_saved_comment_no_resurrection BEFORE INSERT ON sync_saved_comments
      WHEN EXISTS(SELECT 1 FROM sync_deleted_saved_comments WHERE user_id=NEW.user_id AND id=NEW.id)
      BEGIN SELECT RAISE(IGNORE); END`).bind(),
  ]);
  // 幂等补齐历史 D1 库中 sync_spaced_items 与 sync_review_plans 缺失的客户端真实列
  const [spacedInfo, planInfo] = await Promise.all([
    db.prepare('PRAGMA table_info(sync_spaced_items)').bind().all<{ name: string }>(),
    db.prepare('PRAGMA table_info(sync_review_plans)').bind().all<{ name: string }>(),
  ]);
  const spacedCols = new Set(spacedInfo.results.map(r => r.name));
  const planCols = new Set(planInfo.results.map(r => r.name));
  const alterStatements: D1PreparedStatement[] = [];
  if (spacedCols.size > 0) {
    if (!spacedCols.has('interval')) {
      alterStatements.push(db.prepare('ALTER TABLE sync_spaced_items ADD COLUMN interval INTEGER NOT NULL DEFAULT 0').bind());
    }
    if (!spacedCols.has('ease_factor')) {
      alterStatements.push(db.prepare('ALTER TABLE sync_spaced_items ADD COLUMN ease_factor REAL NOT NULL DEFAULT 2.5').bind());
    }
    if (!spacedCols.has('last_rating')) {
      alterStatements.push(db.prepare('ALTER TABLE sync_spaced_items ADD COLUMN last_rating INTEGER NOT NULL DEFAULT 0').bind());
    }
  }
  if (planCols.size > 0) {
    if (!planCols.has('target_type')) {
      alterStatements.push(db.prepare("ALTER TABLE sync_review_plans ADD COLUMN target_type TEXT NOT NULL DEFAULT 'all'").bind());
    }
    if (!planCols.has('identity_id')) {
      alterStatements.push(db.prepare('ALTER TABLE sync_review_plans ADD COLUMN identity_id TEXT').bind());
    }
    if (!planCols.has('subject_id')) {
      alterStatements.push(db.prepare('ALTER TABLE sync_review_plans ADD COLUMN subject_id TEXT').bind());
    }
    if (!planCols.has('is_active')) {
      alterStatements.push(db.prepare('ALTER TABLE sync_review_plans ADD COLUMN is_active INTEGER NOT NULL DEFAULT 1').bind());
    }
  }
  if (alterStatements.length > 0) {
    await db.batch(alterStatements);
  }
  ensuredDbs.add(db);
}

// 每条 SQL 最多 100 个绑定参数。保持输入顺序，按完整事件拆分事务。
// 离线设备之间无法推断真实作答先后；保留事件历史供冲突恢复，投影按入库顺序。
export async function pushMutations(db: D1Database, user: string, device: string, input: unknown, now: number): Promise<number[]> {
  if (!Array.isArray(input) || input.length > 500) throw new Error('Invalid mutation batch');
  await ensureNotesSchema(db);
  for (const mutation of input) {
    if (!mutation || !Number.isSafeInteger(mutation.seq) || mutation.seq <= 0 ||
        typeof mutation.stream !== 'string' || !/^[a-f0-9]{32}$/.test(mutation.stream) ||
        typeof mutation.id !== 'string' || !mutation.id ||
        !['question', 'activity', 'activity_delete', 'flashcard', 'flashcard_delete', 'spaced_item', 'review_plan', 'note', 'note_delete', 'saved_comment', 'saved_comment_delete'].includes(mutation.kind) ||
        !mutation.payload || typeof mutation.payload !== 'object') throw new Error('Invalid mutation');
    const q = mutation.payload;
    if (mutation.kind === 'question') {
      for (const f of ['chapter_id','chapter_parent_id']) {
        if (Object.prototype.hasOwnProperty.call(q,f) && q[f] !== null && typeof q[f] !== 'string') {
          throw new Error(`Invalid question relation ${f}=${String(q[f])}`);
        }
      }
      // 兼容旧版客户端/历史迁移数据中可能存在的 NULL 字段，统一规范化为安全默认值
      if ('user_answer' in q && q.user_answer === null) q.user_answer = '';
      if ('cut_question' in q && q.cut_question === null) q.cut_question = '0';
      if ('status' in q && q.status === null) q.status = 0;
      if ('collection' in q && q.collection === null) q.collection = 0;

      if (('collection' in q && ![0,1].includes(q.collection)) ||
          ('status' in q && ![0,1,2,3,4].includes(q.status)) ||
          ('cut_question' in q && !['0','1'].includes(q.cut_question)) ||
          ('user_answer' in q && typeof q.user_answer !== 'string')) {
        throw new Error(`Invalid question fields for ${mutation.id}: ${JSON.stringify(q)}`);
      }
    }
  }

  const typedInput = input as MutationInput[];
  if (typedInput.length === 0) return [];

  // 1. 并发批量查重 (每条 SQL 最多 1 + 45*2 = 91 参数 <= 100)
  const DEDUP_CHUNK = 45;
  type Seen = {user_id: string; applied: number; stream: string; client_seq: number; kind: string; entity_id: string; payload: string};
  const dedupPromises: Promise<D1Result<Seen>>[] = [];
  for (let i = 0; i < typedInput.length; i += DEDUP_CHUNK) {
    const chunk = typedInput.slice(i, i + DEDUP_CHUNK);
    const conditions = chunk.map(() => '(stream=? AND client_seq=?)').join(' OR ');
    const params: (string | number)[] = [device];
    for (const m of chunk) {
      params.push(m.stream, m.seq);
    }
    dedupPromises.push(
      db.prepare(
        `SELECT user_id, applied, stream, client_seq, kind, entity_id, payload FROM sync_mutations WHERE device_id=? AND (${conditions})`
      ).bind(...params).all<Seen>()
    );
  }
  const dedupResults = await Promise.all(dedupPromises);
  const seenMap = new Map<string, Seen>();
  for (const res of dedupResults) {
    for (const row of res.results) {
      seenMap.set(`${row.stream}:${row.client_seq}`, row);
    }
  }

  const identities = new Set<string>();
  const freshMutations: { mutation: MutationInput; encoded: string }[] = [];

  for (const mutation of typedInput) {
    const encoded = JSON.stringify(mutation.payload);
    const key = `${mutation.stream}:${mutation.seq}`;
    if (identities.has(key)) throw new Error('Duplicate mutation identity');
    identities.add(key);
    const seen = seenMap.get(key);
    if (seen) {
      if (seen.kind !== mutation.kind || seen.entity_id !== mutation.id || seen.payload !== encoded) {
        throw new Error('Mutation identity reused with different content');
      }
      if (seen.user_id !== user || seen.applied !== 1) throw new Error('Unconfirmed mutation');
    } else {
      freshMutations.push({ mutation, encoded });
    }
  }

  if (freshMutations.length) await commitEvents(db, user, device, freshMutations, now);
  return typedInput.map(m => m.seq);
}

async function commitEvents(
  db: D1Database, user: string, device: string,
  freshMutations: { mutation: MutationInput; encoded: string }[], now: number,
): Promise<void> {
  const statements: D1PreparedStatement[] = [];

  // 2. 多行批量插入 sync_mutations (每条 7 个参数，12 条一组 = 84 参数 <= 100)
  const MUT_BATCH = 12;
  for (let i = 0; i < freshMutations.length; i += MUT_BATCH) {
    const slice = freshMutations.slice(i, i + MUT_BATCH);
    const placeholders = slice.map(() => '(?,?,?,?,?,?,?,1)').join(',');
    const params: (string | number)[] = [];
    for (const { mutation, encoded } of slice) {
      params.push(user, device, mutation.stream, mutation.seq, mutation.kind, mutation.id, encoded);
    }
    statements.push(
      db.prepare(
        `INSERT INTO sync_mutations(user_id,device_id,stream,client_seq,kind,entity_id,payload,applied) VALUES ${placeholders}`
      ).bind(...params)
    );
  }

  // 3. 按连续同类型与同字段掩码聚合成多行 SQL，100% 保留事件时序，同时将 SQL 条数压缩 10~20 倍
  let idx = 0;
  while (idx < freshMutations.length) {
    const first = freshMutations[idx].mutation;

    if (first.kind === 'question') {
      const fields = questionFields.filter(f => Object.prototype.hasOwnProperty.call(first.payload, f));
      const fieldKey = fields.join(',');
      const group: MutationInput[] = [first];
      idx++;
      while (idx < freshMutations.length) {
        const next = freshMutations[idx].mutation;
        if (next.kind !== 'question') break;
        const nextFields = questionFields.filter(f => Object.prototype.hasOwnProperty.call(next.payload, f));
        if (nextFields.join(',') !== fieldKey) break;
        group.push(next);
        idx++;
      }

      const colsCount = 3 + fields.length; // user_id, question_id, ...fields, updated_at
      const maxRows = Math.max(1, Math.floor(90 / colsCount));
      for (let g = 0; g < group.length; g += maxRows) {
        const slice = group.slice(g, g + maxRows);
        const rowPh = `(${Array(colsCount).fill('?').join(',')})`;
        const placeholders = slice.map(() => rowPh).join(',');
        const params: unknown[] = [];
        for (const m of slice) {
          params.push(user, m.id, ...fields.map(f => m.payload[f]), now);
        }
        if (fields.length === 0) {
          statements.push(
            db.prepare(
              `INSERT OR IGNORE INTO sync_questions(user_id,question_id,updated_at) VALUES ${placeholders}`
            ).bind(...params)
          );
        } else {
          const updateSet = fields.map(f => `${f}=excluded.${f}`).join(',');
          const diffWhere = fields.map(f => `sync_questions.${f} IS NOT excluded.${f}`).join(' OR ');
          statements.push(
            db.prepare(
              `INSERT INTO sync_questions(user_id,question_id,${fields.join(',')},updated_at) VALUES ${placeholders} ` +
              `ON CONFLICT(user_id,question_id) DO UPDATE SET ${updateSet}, updated_at=excluded.updated_at WHERE ${diffWhere}`
            ).bind(...params)
          );
        }
      }
      continue;
    }

    if (first.kind === 'activity') {
      const group: MutationInput[] = [first];
      idx++;
      while (idx < freshMutations.length && freshMutations[idx].mutation.kind === 'activity') {
        group.push(freshMutations[idx].mutation);
        idx++;
      }
      // 13 个参数/行 -> 7 行一组 = 91 参数 <= 100
      for (let g = 0; g < group.length; g += 7) {
        const slice = group.slice(g, g + 7);
        const placeholders = slice.map(() => '(?,?,?,?,?,?,?,?,?,?,?,?,?)').join(',');
        const params: unknown[] = [];
        for (const m of slice) {
          const q = m.payload;
          params.push(
            user, m.id, Number(q.timestamp) || 0,
            q.bank_id ?? null, q.question_id ?? null, q.identity_id ?? null, q.subject_id ?? null,
            q.chapter_id ?? null, q.is_right ?? null, Number(q.duration) || 0, q.title ?? 'NewAnswer', q.description ?? '', now
          );
        }
        statements.push(
          db.prepare(
            `INSERT OR IGNORE INTO sync_activities(user_id,id,timestamp,bank_id,question_id,identity_id,subject_id,chapter_id,is_right,duration,title,description,created_at) VALUES ${placeholders}`
          ).bind(...params)
        );
      }
      continue;
    }

    if (first.kind === 'activity_delete') {
      const group: MutationInput[] = [first];
      idx++;
      while (idx < freshMutations.length && freshMutations[idx].mutation.kind === 'activity_delete') {
        group.push(freshMutations[idx].mutation);
        idx++;
      }
      for (let g = 0; g < group.length; g += 45) {
        const slice = group.slice(g, g + 45);
        const placeholders = slice.map(() => '(?,?)').join(',');
        const insParams: unknown[] = [];
        for (const m of slice) insParams.push(user, m.id);
        statements.push(db.prepare(`INSERT OR IGNORE INTO sync_deleted_activities(user_id,id) VALUES ${placeholders}`).bind(...insParams));
        const inPh = slice.map(() => '?').join(',');
        statements.push(db.prepare(`DELETE FROM sync_activities WHERE user_id=? AND id IN (${inPh})`).bind(user, ...slice.map(m => m.id)));
      }
      continue;
    }

    if (first.kind === 'flashcard_delete') {
      const group: MutationInput[] = [first];
      idx++;
      while (idx < freshMutations.length && freshMutations[idx].mutation.kind === 'flashcard_delete') {
        group.push(freshMutations[idx].mutation);
        idx++;
      }
      for (let g = 0; g < group.length; g += 45) {
        const slice = group.slice(g, g + 45);
        const placeholders = slice.map(() => '(?,?)').join(',');
        const insParams: unknown[] = [];
        for (const m of slice) insParams.push(user, m.id);
        statements.push(db.prepare(`INSERT OR IGNORE INTO sync_deleted_flashcards(user_id,id) VALUES ${placeholders}`).bind(...insParams));
        const inPh = slice.map(() => '?').join(',');
        statements.push(db.prepare(`DELETE FROM sync_flashcards WHERE user_id=? AND id IN (${inPh})`).bind(user, ...slice.map(m => m.id)));
      }
      continue;
    }

    if (first.kind === 'flashcard') {
      const group: MutationInput[] = [first];
      idx++;
      while (idx < freshMutations.length && freshMutations[idx].mutation.kind === 'flashcard') {
        group.push(freshMutations[idx].mutation);
        idx++;
      }
      // 9 个参数/行 -> 10 行一组 = 90 参数 <= 100
      for (let g = 0; g < group.length; g += 10) {
        const slice = group.slice(g, g + 10);
        const placeholders = slice.map(() => '(?,?,?,?,?,?,?,?,?)').join(',');
        const params: unknown[] = [];
        for (const m of slice) {
          const q = m.payload;
          params.push(user, m.id, q.title ?? '', q.front ?? '', q.back ?? '', q.question_id ?? null, q.tags ?? null, Number(q.created_at) || now, Number(q.updated_at) || now);
        }
        statements.push(
          db.prepare(
            `INSERT INTO sync_flashcards(user_id,id,title,front,back,question_id,tags,created_at,updated_at) VALUES ${placeholders} ` +
            `ON CONFLICT(user_id,id) DO UPDATE SET title=excluded.title, front=excluded.front, back=excluded.back, question_id=excluded.question_id, tags=excluded.tags, updated_at=excluded.updated_at ` +
            `WHERE sync_flashcards.updated_at <= excluded.updated_at`
          ).bind(...params)
        );
      }
      continue;
    }

    if (first.kind === 'spaced_item') {
      const group: MutationInput[] = [first];
      idx++;
      while (idx < freshMutations.length && freshMutations[idx].mutation.kind === 'spaced_item') {
        group.push(freshMutations[idx].mutation);
        idx++;
      }
      // 14 个参数/行 -> 6 行一组 = 84 参数 <= 100
      for (let g = 0; g < group.length; g += 6) {
        const slice = group.slice(g, g + 6);
        const placeholders = slice.map(() => '(?,?,?,?,?,?,?,?,?,?,?,?,?,?)').join(',');
        const params: unknown[] = [];
        for (const m of slice) {
          const q = m.payload;
          const easeFactor = Number(q.ease_factor);
          params.push(
            user,
            m.id,
            normalizeSpacedItemType(q.item_type),
            q.plan_id ?? null,
            Number(q.state) || 0,
            Number(q.reps) || 0,
            Number(q.lapses) || 0,
            Number(q.interval) || 0,
            Number.isFinite(easeFactor) && easeFactor > 0 ? easeFactor : 2.5,
            Number(q.due_date) || 0,
            Number(q.last_review_at) || 0,
            Number(q.last_rating) || 0,
            q.extra ?? null,
            Number(q.updated_at) || Number(q.last_review_at) || now,
          );
        }
        statements.push(
          db.prepare(
            `INSERT INTO sync_spaced_items(user_id,item_id,item_type,plan_id,state,reps,lapses,interval,ease_factor,due_date,last_review_at,last_rating,extra,updated_at) VALUES ${placeholders} ` +
            `ON CONFLICT(user_id,item_id) DO UPDATE SET item_type=excluded.item_type, plan_id=excluded.plan_id, state=excluded.state, reps=excluded.reps, lapses=excluded.lapses, interval=excluded.interval, ease_factor=excluded.ease_factor, due_date=excluded.due_date, last_review_at=excluded.last_review_at, last_rating=excluded.last_rating, extra=excluded.extra, updated_at=excluded.updated_at ` +
            `WHERE sync_spaced_items.updated_at <= excluded.updated_at`
          ).bind(...params)
        );
      }
      continue;
    }

    if (first.kind === 'review_plan') {
      const group: MutationInput[] = [first];
      idx++;
      while (idx < freshMutations.length && freshMutations[idx].mutation.kind === 'review_plan') {
        group.push(freshMutations[idx].mutation);
        idx++;
      }
      // 14 个参数/行 -> 6 行一组 = 84 参数 <= 100
      for (let g = 0; g < group.length; g += 6) {
        const slice = group.slice(g, g + 6);
        const placeholders = slice.map(() => '(?,?,?,?,?,?,?,?,?,?,?,?,?,?)').join(',');
        const params: unknown[] = [];
        for (const m of slice) {
          const q = m.payload;
          params.push(
            user,
            m.id,
            q.name ?? '',
            q.target_type ?? 'all',
            q.bank_id ?? null,
            q.identity_id ?? null,
            q.subject_id ?? null,
            Number(q.daily_new_target) || 20,
            Number(q.daily_review_limit) || 50,
            q.source_types ?? 'wrong,collected,note',
            q.covered_subjects ?? '',
            q.is_active === undefined || q.is_active === null ? 1 : (Number(q.is_active) ? 1 : 0),
            Number(q.created_at) || now,
            Number(q.updated_at) || now,
          );
        }
        statements.push(
          db.prepare(
            `INSERT INTO sync_review_plans(user_id,id,name,target_type,bank_id,identity_id,subject_id,daily_new_target,daily_review_limit,source_types,covered_subjects,is_active,created_at,updated_at) VALUES ${placeholders} ` +
            `ON CONFLICT(user_id,id) DO UPDATE SET name=excluded.name, target_type=excluded.target_type, bank_id=excluded.bank_id, identity_id=excluded.identity_id, subject_id=excluded.subject_id, daily_new_target=excluded.daily_new_target, daily_review_limit=excluded.daily_review_limit, source_types=excluded.source_types, covered_subjects=excluded.covered_subjects, is_active=excluded.is_active, updated_at=excluded.updated_at ` +
            `WHERE sync_review_plans.updated_at <= excluded.updated_at`
          ).bind(...params)
        );
      }
      continue;
    }

    if (first.kind === 'note_delete') {
      const group: MutationInput[] = [first];
      idx++;
      while (idx < freshMutations.length && freshMutations[idx].mutation.kind === 'note_delete') {
        group.push(freshMutations[idx].mutation);
        idx++;
      }
      for (let g = 0; g < group.length; g += 45) {
        const slice = group.slice(g, g + 45);
        const placeholders = slice.map(() => '(?,?)').join(',');
        const insParams: unknown[] = [];
        for (const m of slice) insParams.push(user, m.id);
        statements.push(db.prepare(`INSERT OR IGNORE INTO sync_deleted_notes(user_id,id) VALUES ${placeholders}`).bind(...insParams));
        const inPh = slice.map(() => '?').join(',');
        statements.push(db.prepare(`DELETE FROM sync_notes WHERE user_id=? AND id IN (${inPh})`).bind(user, ...slice.map(m => m.id)));
      }
      continue;
    }

    if (first.kind === 'note') {
      const group: MutationInput[] = [first];
      idx++;
      while (idx < freshMutations.length && freshMutations[idx].mutation.kind === 'note') {
        group.push(freshMutations[idx].mutation);
        idx++;
      }
      // 8 个参数/行 -> 11 行一组 = 88 参数 <= 100
      for (let g = 0; g < group.length; g += 11) {
        const slice = group.slice(g, g + 11);
        const placeholders = slice.map(() => '(?,?,?,?,?,?,?,?)').join(',');
        const params: unknown[] = [];
        for (const m of slice) {
          const q = m.payload;
          params.push(
            user, m.id, q.remote_id ?? null, String(q.question_id ?? ''),
            q.content ?? '', typeof q.imgs === 'string' ? q.imgs : JSON.stringify(q.imgs ?? []),
            Number(q.timestamp) || now, Number(q.updated_at) || now
          );
        }
        statements.push(
          db.prepare(
            `INSERT INTO sync_notes(user_id,id,remote_id,question_id,content,imgs,timestamp,updated_at) VALUES ${placeholders} ` +
            `ON CONFLICT(user_id,id) DO UPDATE SET remote_id=COALESCE(excluded.remote_id, sync_notes.remote_id), question_id=excluded.question_id, content=excluded.content, imgs=excluded.imgs, timestamp=excluded.timestamp, updated_at=excluded.updated_at ` +
            `WHERE sync_notes.updated_at <= excluded.updated_at`
          ).bind(...params)
        );
      }
      continue;
    }

    if (first.kind === 'saved_comment_delete') {
      const group: MutationInput[] = [first];
      idx++;
      while (idx < freshMutations.length && freshMutations[idx].mutation.kind === 'saved_comment_delete') {
        group.push(freshMutations[idx].mutation);
        idx++;
      }
      for (let g = 0; g < group.length; g += 45) {
        const slice = group.slice(g, g + 45);
        const placeholders = slice.map(() => '(?,?)').join(',');
        const insParams: unknown[] = [];
        for (const m of slice) insParams.push(user, m.id);
        statements.push(db.prepare(`INSERT OR IGNORE INTO sync_deleted_saved_comments(user_id,id) VALUES ${placeholders}`).bind(...insParams));
        const inPh = slice.map(() => '?').join(',');
        statements.push(db.prepare(`DELETE FROM sync_saved_comments WHERE user_id=? AND id IN (${inPh})`).bind(user, ...slice.map(m => m.id)));
      }
      continue;
    }

    if (first.kind === 'saved_comment') {
      const group: MutationInput[] = [first];
      idx++;
      while (idx < freshMutations.length && freshMutations[idx].mutation.kind === 'saved_comment') {
        group.push(freshMutations[idx].mutation);
        idx++;
      }
      // 19 个参数/行 -> 5 行一组 = 95 参数 <= 100
      for (let g = 0; g < group.length; g += 5) {
        const slice = group.slice(g, g + 5);
        const placeholders = slice.map(() => '(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)').join(',');
        const params: unknown[] = [];
        for (const m of slice) {
          const q = m.payload;
          params.push(
            user, m.id, String(q.comment_id ?? ''), String(q.question_id ?? ''),
            String(q.category ?? 'praise'), String(q.user_id ?? ''),
            String(q.nickname ?? ''), String(q.avatar ?? ''), String(q.school ?? ''),
            String(q.content ?? ''), Number(q.praise_num) || 0, Number(q.oppose_num) || 0,
            Number(q.replies) || 0, String(q.floor_num ?? '1'), String(q.ctime ?? ''),
            String(q.img_watermark ?? ''),
            typeof q.reply_json === 'string' ? q.reply_json : JSON.stringify(q.reply_json ?? []),
            Number(q.timestamp) || now, Number(q.updated_at) || now
          );
        }
        statements.push(
          db.prepare(
            `INSERT INTO sync_saved_comments(user_id,id,comment_id,question_id,category,author_user_id,nickname,avatar,school,content,praise_num,oppose_num,replies,floor_num,ctime,img_watermark,reply_json,timestamp,updated_at) VALUES ${placeholders} ` +
            `ON CONFLICT(user_id,id) DO UPDATE SET comment_id=excluded.comment_id, question_id=excluded.question_id, category=excluded.category, author_user_id=excluded.author_user_id, nickname=excluded.nickname, avatar=excluded.avatar, school=excluded.school, content=excluded.content, praise_num=excluded.praise_num, oppose_num=excluded.oppose_num, replies=excluded.replies, floor_num=excluded.floor_num, ctime=excluded.ctime, img_watermark=excluded.img_watermark, reply_json=excluded.reply_json, timestamp=excluded.timestamp, updated_at=excluded.updated_at ` +
            `WHERE sync_saved_comments.updated_at <= excluded.updated_at`
          ).bind(...params)
        );
      }
      continue;
    }
  }

  // 同一事务内写事件、投影和触发器产生的游标。查重后如有并发写入，
  // 唯一约束使整个分片回滚，重试时再查重，避免旧请求覆盖较新的结果。
  if (statements.length <= 200) {
    await db.batch(statements);
    return;
  }
  const mid = Math.floor(freshMutations.length / 2);
  if (!mid) throw new Error('Mutation exceeds transaction budget');
  await commitEvents(db, user, device, freshMutations.slice(0, mid), now);
  await commitEvents(db, user, device, freshMutations.slice(mid), now);
}

export async function pullChanges(db: D1Database, user: string, cursor: number, through?: number) {
  if (!Number.isSafeInteger(cursor) || cursor < 0 ||
      (through !== undefined && (!Number.isSafeInteger(through) || through < cursor))) throw new Error('Invalid pull cursor');
  await ensureNotesSchema(db);
  const maximum = await db.prepare('SELECT COALESCE(MAX(seq),0) AS seq FROM sync_changes WHERE user_id=?').bind(user).first<{seq: number}>();
  const high = through ?? maximum!.seq;
  const rows = await db.prepare('SELECT seq,kind FROM sync_changes WHERE user_id=? AND seq>? AND seq<=? ORDER BY seq LIMIT 501').bind(user,cursor,high).all<{seq:number;kind:string}>();
  const page = rows.results.slice(0,500);
  const next = page.length ? page[page.length-1].seq : high;
  // 空页和稀疏页不必逐个访问没有变更的实体表。
  const kinds = new Set(page.map(row => row.kind));
  const activities = !kinds.has('activity') ? {results: []} : await db.prepare(`SELECT DISTINCT a.id,a.timestamp,a.bank_id,a.question_id,a.identity_id,a.subject_id,a.chapter_id,a.is_right,a.duration,a.title,a.description
    FROM sync_changes c JOIN sync_activities a ON a.user_id=c.user_id AND a.id=c.entity_id
    WHERE c.user_id=? AND c.kind='activity' AND c.seq>? AND c.seq<=? ORDER BY c.seq`).bind(user,cursor,next).all();
  const questions = !kinds.has('question') ? {results: []} : await db.prepare(`SELECT DISTINCT q.question_id AS id,q.chapter_id,q.chapter_parent_id,q.cut_question,q.user_answer,q.status,q.collection,q.updated_at
    FROM sync_changes c JOIN sync_questions q ON q.user_id=c.user_id AND q.question_id=c.entity_id
    WHERE c.user_id=? AND c.kind='question' AND c.seq>? AND c.seq<=? ORDER BY c.seq`).bind(user,cursor,next).all();
  const deleted = !kinds.has('activity_delete') ? {results: []} : await db.prepare(`SELECT DISTINCT d.id FROM sync_changes c JOIN sync_deleted_activities d ON d.user_id=c.user_id AND d.id=c.entity_id WHERE c.user_id=? AND c.kind='activity_delete' AND c.seq>? AND c.seq<=? ORDER BY c.seq`).bind(user,cursor,next).all<{id:string}>();
  const flashcards = !kinds.has('flashcard') ? {results: []} : await db.prepare(`SELECT DISTINCT f.id, f.title, f.front, f.back, f.question_id, f.tags, f.created_at, f.updated_at
    FROM sync_changes c JOIN sync_flashcards f ON f.user_id=c.user_id AND f.id=c.entity_id
    WHERE c.user_id=? AND c.kind='flashcard' AND c.seq>? AND c.seq<=? ORDER BY c.seq`).bind(user,cursor,next).all();
  const deletedFlashcards = !kinds.has('flashcard_delete') ? {results: []} : await db.prepare(`SELECT DISTINCT d.id FROM sync_changes c JOIN sync_deleted_flashcards d ON d.user_id=c.user_id AND d.id=c.entity_id WHERE c.user_id=? AND c.kind='flashcard_delete' AND c.seq>? AND c.seq<=? ORDER BY c.seq`).bind(user,cursor,next).all<{id:string}>();
  const spacedItems = !kinds.has('spaced_item') ? {results: []} : await db.prepare(`SELECT DISTINCT s.item_id, s.item_type, s.plan_id, s.state, s.reps, s.lapses, s.interval, s.ease_factor, s.due_date, s.last_review_at, s.last_rating, s.extra
    FROM sync_changes c JOIN sync_spaced_items s ON s.user_id=c.user_id AND s.item_id=c.entity_id
    WHERE c.user_id=? AND c.kind='spaced_item' AND c.seq>? AND c.seq<=? ORDER BY c.seq`).bind(user,cursor,next).all<Record<string, unknown>>();
  const normalizedSpacedItems = spacedItems.results.map(item => ({
    ...item,
    item_type: normalizeSpacedItemType(item.item_type),
  }));
  const reviewPlans = !kinds.has('review_plan') ? {results: []} : await db.prepare(`SELECT DISTINCT p.id, p.name, p.target_type, p.bank_id, p.identity_id, p.subject_id, p.source_types, p.covered_subjects, p.daily_new_target, p.daily_review_limit, p.is_active, p.created_at, p.updated_at
    FROM sync_changes c JOIN sync_review_plans p ON p.user_id=c.user_id AND p.id=c.entity_id
    WHERE c.user_id=? AND c.kind='review_plan' AND c.seq>? AND c.seq<=? ORDER BY c.seq`).bind(user,cursor,next).all();
  const notes = !kinds.has('note') ? {results: []} : await db.prepare(`SELECT DISTINCT n.id, n.remote_id, n.question_id, n.content, n.imgs, n.timestamp, n.updated_at
    FROM sync_changes c JOIN sync_notes n ON n.user_id=c.user_id AND n.id=c.entity_id
    WHERE c.user_id=? AND c.kind='note' AND c.seq>? AND c.seq<=? ORDER BY c.seq`).bind(user,cursor,next).all();
  const deletedNotes = !kinds.has('note_delete') ? {results: []} : await db.prepare(`SELECT DISTINCT d.id FROM sync_changes c JOIN sync_deleted_notes d ON d.user_id=c.user_id AND d.id=c.entity_id WHERE c.user_id=? AND c.kind='note_delete' AND c.seq>? AND c.seq<=? ORDER BY c.seq`).bind(user,cursor,next).all<{id:string}>();
  const savedComments = !kinds.has('saved_comment') ? {results: []} : await db.prepare(`SELECT DISTINCT sc.id, sc.comment_id, sc.question_id, sc.category, sc.author_user_id AS user_id, sc.nickname, sc.avatar, sc.school, sc.content, sc.praise_num, sc.oppose_num, sc.replies, sc.floor_num, sc.ctime, sc.img_watermark, sc.reply_json, sc.timestamp, sc.updated_at
    FROM sync_changes c JOIN sync_saved_comments sc ON sc.user_id=c.user_id AND sc.id=c.entity_id
    WHERE c.user_id=? AND c.kind='saved_comment' AND c.seq>? AND c.seq<=? ORDER BY c.seq`).bind(user,cursor,next).all();
  const deletedSavedComments = !kinds.has('saved_comment_delete') ? {results: []} : await db.prepare(`SELECT DISTINCT d.id FROM sync_changes c JOIN sync_deleted_saved_comments d ON d.user_id=c.user_id AND d.id=c.entity_id WHERE c.user_id=? AND c.kind='saved_comment_delete' AND c.seq>? AND c.seq<=? ORDER BY c.seq`).bind(user,cursor,next).all<{id:string}>();

  return {
    pull_deleted_activities: deleted.results.map(d=>d.id),
    pull_activities: activities.results,
    pull_questions: questions.results,
    pull_flashcards: flashcards.results,
    pull_deleted_flashcards: deletedFlashcards.results.map(d=>d.id),
    pull_spaced_items: normalizedSpacedItems,
    pull_review_plans: reviewPlans.results,
    pull_notes: notes.results,
    pull_deleted_notes: deletedNotes.results.map(d=>d.id),
    pull_saved_comments: savedComments.results,
    pull_deleted_saved_comments: deletedSavedComments.results.map(d=>d.id),
    next_cursor: next,
    high_watermark: high,
    has_more: rows.results.length > 500,
  };
}
