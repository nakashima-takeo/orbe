import Foundation

extension JobDatabase {
  static let version: Int32 = 1

  /// DB を作った直後に書き、以後は変えない。
  static func recordHistoryStart(in db: SQLiteDatabase, now: Date) throws {
    try db.run(
      "INSERT INTO history_start (id, started_at) VALUES (1, ?1) ON CONFLICT (id) DO NOTHING",
      [.date(now)])
  }

  /// 3 つ以上の値を並べた `IN` を、CHECK か索引の WHERE に書くと、SQLite が文を実行するたびに一時的な表を作り、保存が 2 倍以上遅くなる。`=` と
  /// `OR` で書く。
  static let schema = """
    CREATE TABLE last_version (
      id INTEGER PRIMARY KEY CHECK (id = 1),
      version INTEGER NOT NULL CHECK (version >= 1)
    ) STRICT;

    -- この DB が履歴を持ち始めた時刻。これより前に作られた会話は、参照が無くても、使われていなかったとは言えない。
    CREATE TABLE history_start (
      id INTEGER PRIMARY KEY CHECK (id = 1),
      started_at INTEGER NOT NULL
    ) STRICT;

    CREATE TABLE calendars (
      id TEXT PRIMARY KEY CHECK (length(id) > 0),
      version INTEGER NOT NULL CHECK (version >= 1),
      definition_json TEXT NOT NULL
    ) STRICT;

    CREATE TABLE resources (
      name TEXT PRIMARY KEY CHECK (length(name) > 0),
      version INTEGER NOT NULL CHECK (version >= 1),
      capacity INTEGER NOT NULL CHECK (capacity >= 1)
    ) STRICT;

    CREATE TABLE jobs (
      number INTEGER PRIMARY KEY,
      workspace_id TEXT NOT NULL,
      id TEXT NOT NULL CHECK (length(id) > 0),
      version INTEGER NOT NULL CHECK (version >= 1),
      enabled INTEGER NOT NULL CHECK (enabled IN (0, 1)),
      definition_json TEXT NOT NULL,
      UNIQUE (workspace_id, id)
    ) STRICT;

    CREATE TABLE triggers (
      job_number INTEGER NOT NULL REFERENCES jobs(number) ON DELETE CASCADE,
      id TEXT NOT NULL CHECK (length(id) > 0),
      kind TEXT NOT NULL,
      -- 予定のきっかけだけが使う。
      evaluated_at INTEGER NOT NULL,
      -- ここから下は、できごとで起動するきっかけだけが使う。
      stopped_at INTEGER,
      stop_reason TEXT,
      launched_at INTEGER,
      pending_json TEXT,
      repeat_count INTEGER,
      repeat_since INTEGER,
      condition_error TEXT,
      checked_at INTEGER,
      check_json TEXT,
      PRIMARY KEY (job_number, id),
      CHECK ((stopped_at IS NULL) = (stop_reason IS NULL)),
      CHECK ((repeat_count IS NULL) = (repeat_since IS NULL)),
      CHECK ((checked_at IS NULL) = (check_json IS NULL))
    ) STRICT;

    -- 終わりの記録が無い、監視コマンドの確認。きっかけの行に持つと、コマンドが止まる前にきっかけが無くなったとき、一緒に消える。
    CREATE TABLE open_checks (
      id TEXT PRIMARY KEY,
      process_group INTEGER NOT NULL
    ) STRICT;

    CREATE TABLE planned_run_changes (
      job_number INTEGER NOT NULL,
      trigger_id TEXT NOT NULL,
      scheduled_at INTEGER NOT NULL,
      status TEXT NOT NULL CHECK (
        status = 'planned' OR status = 'held' OR status = 'skipped' OR status = 'started'
      ),
      moved_to INTEGER,
      PRIMARY KEY (job_number, trigger_id, scheduled_at),
      FOREIGN KEY (job_number, trigger_id) REFERENCES triggers(job_number, id) ON DELETE CASCADE,
      CHECK (status <> 'planned' OR moved_to IS NOT NULL)
    ) STRICT;

    CREATE TABLE runs (
      id TEXT PRIMARY KEY,
      position INTEGER NOT NULL UNIQUE,
      -- 登録したジョブの番号。ジョブの履歴は、これで引く。ジョブを削除した後と、ほかのジョブから呼ばれた実行では NULL。
      job_number INTEGER REFERENCES jobs(number) ON DELETE SET NULL,
      workspace_id TEXT NOT NULL,
      job_id TEXT NOT NULL CHECK (length(job_id) > 0),
      caller_run TEXT REFERENCES runs(id) ON DELETE CASCADE,
      caller_step TEXT,
      status TEXT NOT NULL CHECK (
        status = 'held' OR status = 'queued' OR status = 'running' OR status = 'waitingInput'
        OR status = 'succeeded' OR status = 'failed' OR status = 'skipped' OR status = 'cancelled'
      ),
      accepted_at INTEGER NOT NULL,
      started_at INTEGER,
      ended_at INTEGER,
      stage TEXT NOT NULL CHECK (
        stage = 'waiting' OR stage = 'begun' OR stage = 'dismissed' OR stage = 'expired'
      ),
      waiting_since INTEGER,
      cancel_requested INTEGER NOT NULL CHECK (cancel_requested IN (0, 1)),
      reason TEXT,
      trigger_id TEXT NOT NULL,
      trigger_kind TEXT NOT NULL,
      payload_json TEXT,
      params_json TEXT NOT NULL,
      definition_json TEXT NOT NULL,
      directory TEXT,
      carried_over INTEGER NOT NULL CHECK (carried_over IN (0, 1)),
      -- この実行が作った git worktree。作っていなければ、どの列も NULL。
      worktree_state TEXT CHECK (
        worktree_state = 'creating' OR worktree_state = 'ready' OR worktree_state = 'removing'
        OR worktree_state = 'removed' OR worktree_state = 'kept'
      ),
      worktree_repository TEXT,
      worktree_path TEXT,
      worktree_branch TEXT,
      worktree_folder TEXT,
      worktree_commit TEXT,
      worktree_fetch_failure TEXT,
      worktree_reason TEXT,
      CHECK ((caller_run IS NULL) = (caller_step IS NULL)),
      CHECK (caller_run IS NULL OR job_number IS NULL),
      CHECK (stage = 'waiting' OR waiting_since IS NULL),
      CHECK (
        (ended_at IS NULL)
        = (status = 'held' OR status = 'queued' OR status = 'running' OR status = 'waitingInput')
      ),
      CHECK (worktree_state IS NULL OR (
        worktree_repository IS NOT NULL AND worktree_path IS NOT NULL AND worktree_branch IS NOT NULL
        AND worktree_folder IS NOT NULL AND worktree_commit IS NOT NULL))
    ) STRICT;

    CREATE INDEX idx_runs_job_position ON runs (job_number, position);
    CREATE INDEX idx_runs_caller ON runs (caller_run) WHERE caller_run IS NOT NULL;
    CREATE INDEX idx_runs_active ON runs (position) WHERE ended_at IS NULL;
    CREATE INDEX idx_runs_job_ended ON runs (job_number, (started_at IS NULL), ended_at, position);
    -- ジョブの無い実行を探す。列を変えると、SQLite がこの索引を選ばず、呼ばれた実行もすべて読むことがある。`EXPLAIN QUERY PLAN` で確かめる。
    CREATE INDEX idx_runs_ownerless ON runs (job_number) WHERE job_number IS NULL AND caller_run IS NULL;

    -- 片付けの済んでいない作業場。起動したときの続きと、消してはいけない履歴を、これで引く。
    CREATE INDEX idx_runs_unsettled_worktree ON runs (worktree_state)
      WHERE \(isUnsettled);

    CREATE TABLE step_attempts (
      run_id TEXT NOT NULL REFERENCES runs(id) ON DELETE CASCADE,
      step_id TEXT NOT NULL,
      number INTEGER NOT NULL CHECK (number >= 1),
      started_at INTEGER NOT NULL,
      ended_at INTEGER,
      outcome TEXT CHECK (outcome IN ('succeeded', 'failed')),
      reason TEXT,
      exit_code INTEGER,
      output TEXT,
      output_truncated INTEGER NOT NULL DEFAULT 0 CHECK (output_truncated IN (0, 1)),
      error_output TEXT,
      error_output_truncated INTEGER NOT NULL DEFAULT 0 CHECK (error_output_truncated IN (0, 1)),
      json TEXT,
      conversation_id TEXT,
      PRIMARY KEY (run_id, step_id, number),
      CHECK ((ended_at IS NULL) = (outcome IS NULL))
    ) STRICT;

    -- 使っている会話をすべて取り出すための索引。無いと、長い出力より後ろの列の `conversation_id` を、全行走査で読む。
    CREATE INDEX idx_attempts_conversation ON step_attempts (conversation_id)
      WHERE conversation_id IS NOT NULL;

    -- 動かしたプロセスグループ。1 つの会話は、子の会話や引き継ぎのたびに、別のグループを作る。
    CREATE TABLE step_processes (
      run_id TEXT NOT NULL,
      step_id TEXT NOT NULL,
      attempt INTEGER NOT NULL,
      process_group INTEGER NOT NULL,
      PRIMARY KEY (run_id, step_id, attempt, process_group),
      FOREIGN KEY (run_id, step_id, attempt)
        REFERENCES step_attempts(run_id, step_id, number) ON DELETE CASCADE
    ) STRICT;

    CREATE TABLE step_runs (
      run_id TEXT NOT NULL REFERENCES runs(id) ON DELETE CASCADE,
      step_id TEXT NOT NULL,
      state TEXT NOT NULL CHECK (
        state = 'planned' OR state = 'queued' OR state = 'running' OR state = 'waitingInput'
        OR state = 'ended' OR state = 'cancelled'
      ),
      queued_since INTEGER,
      outcome TEXT CHECK (outcome = 'succeeded' OR outcome = 'failed' OR outcome = 'skipped'),
      result_attempt INTEGER,
      mark TEXT CHECK (mark = 'hold' OR mark = 'skip' OR mark = 'succeed'),
      is_forced INTEGER NOT NULL CHECK (is_forced IN (0, 1)),
      reason TEXT,
      called_run TEXT,
      PRIMARY KEY (run_id, step_id),
      FOREIGN KEY (run_id, step_id, result_attempt) REFERENCES step_attempts(run_id, step_id, number),
      CHECK (state = 'queued' OR queued_since IS NULL),
      CHECK (CASE state WHEN 'ended' THEN outcome IS NOT NULL WHEN 'cancelled' THEN 1 ELSE outcome IS NULL END),
      CHECK (result_attempt IS NULL OR outcome IS NOT NULL)
    ) STRICT;
    """
}
