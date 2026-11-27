import { Injectable, OnModuleInit } from "@nestjs/common";
import { mkdirSync } from "node:fs";
import path from "node:path";
import { DatabaseSync } from "node:sqlite";
import { Subject } from "rxjs";
import { cfg } from "../config";

export type ActivityKind =
  | "task_started" | "task_finished" | "task_failed" | "thought" | "tool_call"
  | "payment_required" | "mandate_verified" | "mandate_invalid"
  | "blocked" | "blocked_onchain" | "paid" | "delivered" | "confirmed" | "rejected"
  | "awaiting_delivery" | "refunded" | "released" | "injection_detected" | "error";

export interface Activity {
  id: number;
  ts: number;               // unix ms
  taskId: string | null;
  kind: ActivityKind;
  message: string;          // plain English, shown on the dashboard
  seller?: string | null;
  amount?: string | null;   // tUSD8 base units
  escrowId?: string | null;
  txHash?: string | null;
  data?: unknown;
}

export interface EscrowRow {
  id: string; taskId: string | null; seller: string; resource: string | null; amount: string;
  status: "open" | "delivered" | "confirmed" | "rejected" | "released" | "refunded";
  deliverBy: number; reviewEndsAt: number | null; receiptHash: string | null; responseHash: string | null;
  reason: string; reasonHash: string; openTx: string; settleTx: string | null; createdAt: number;
}

export interface TaskRow { id: string; prompt: string; brain: string; status: "queued" | "running" | "done" | "failed"; result: string | null; createdAt: number; finishedAt: number | null }

/** Audit trail: every attempt (paid, blocked, refunded, with the reason) in SQLite, streamed live over SSE. */
@Injectable()
export class ActivityService implements OnModuleInit {
  readonly stream = new Subject<Activity>();
  private db!: DatabaseSync;

  onModuleInit() {
    mkdirSync(path.dirname(cfg.dbPath), { recursive: true });
    this.db = new DatabaseSync(cfg.dbPath);
    this.db.exec(`
      PRAGMA journal_mode = WAL;
      CREATE TABLE IF NOT EXISTS activity (
        id INTEGER PRIMARY KEY AUTOINCREMENT, ts INTEGER NOT NULL, task_id TEXT, kind TEXT NOT NULL, message TEXT NOT NULL,
        seller TEXT, amount TEXT, escrow_id TEXT, tx_hash TEXT, data TEXT);
      CREATE TABLE IF NOT EXISTS escrows (
        id TEXT PRIMARY KEY, task_id TEXT, seller TEXT NOT NULL, resource TEXT, amount TEXT NOT NULL, status TEXT NOT NULL,
        deliver_by INTEGER NOT NULL, review_ends_at INTEGER, receipt_hash TEXT, response_hash TEXT,
        reason TEXT NOT NULL, reason_hash TEXT NOT NULL, open_tx TEXT NOT NULL, settle_tx TEXT, created_at INTEGER NOT NULL);
      CREATE TABLE IF NOT EXISTS idempotency (key TEXT PRIMARY KEY, escrow_id TEXT NOT NULL, created_at INTEGER NOT NULL);
      CREATE TABLE IF NOT EXISTS tasks (
        id TEXT PRIMARY KEY, prompt TEXT NOT NULL, brain TEXT NOT NULL, status TEXT NOT NULL, result TEXT,
        created_at INTEGER NOT NULL, finished_at INTEGER);
    `);
  }

  // ------------------------------------------------------------- activity
  log(a: Omit<Activity, "id" | "ts">): Activity {
    const ts = Date.now();
    const r = this.db.prepare(
      "INSERT INTO activity (ts, task_id, kind, message, seller, amount, escrow_id, tx_hash, data) VALUES (?,?,?,?,?,?,?,?,?)",
    ).run(ts, a.taskId ?? null, a.kind, a.message, a.seller ?? null, a.amount ?? null, a.escrowId ?? null, a.txHash ?? null,
      a.data === undefined ? null : JSON.stringify(a.data, (_k, v) => (typeof v === "bigint" ? v.toString() : v)));
    const row: Activity = { ...a, id: Number(r.lastInsertRowid), ts };
    this.stream.next(row);
    return row;
  }

  list(limit = 200, taskId?: string): Activity[] {
    const rows = taskId
      ? this.db.prepare("SELECT * FROM activity WHERE task_id = ? ORDER BY id DESC LIMIT ?").all(taskId, limit)
      : this.db.prepare("SELECT * FROM activity ORDER BY id DESC LIMIT ?").all(limit);
    return rows.map((r: any) => ({
      id: r.id, ts: r.ts, taskId: r.task_id, kind: r.kind, message: r.message, seller: r.seller, amount: r.amount,
      escrowId: r.escrow_id, txHash: r.tx_hash, data: r.data ? JSON.parse(r.data) : undefined,
    }));
  }

  // ------------------------------------------------------------- escrows
  saveEscrow(e: EscrowRow) {
    this.db.prepare(`INSERT OR REPLACE INTO escrows VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)`).run(
      e.id, e.taskId, e.seller, e.resource, e.amount, e.status, e.deliverBy, e.reviewEndsAt, e.receiptHash, e.responseHash,
      e.reason, e.reasonHash, e.openTx, e.settleTx, e.createdAt);
  }

  updateEscrow(id: string, patch: Partial<Pick<EscrowRow, "status" | "reviewEndsAt" | "receiptHash" | "responseHash" | "settleTx">>) {
    const e = this.escrow(id);
    if (e) this.saveEscrow({ ...e, ...patch });
  }

  escrow(id: string): EscrowRow | undefined {
    const r = this.db.prepare("SELECT * FROM escrows WHERE id = ?").get(id);
    return r ? toEscrow(r) : undefined;
  }

  escrows(status?: EscrowRow["status"][]): EscrowRow[] {
    const rows = this.db.prepare("SELECT * FROM escrows ORDER BY created_at DESC").all().map(toEscrow);
    return status ? rows.filter((r) => status.includes(r.status)) : rows;
  }

  // ------------------------------------------------------------- idempotency
  idempotent(key: string): string | undefined {
    return (this.db.prepare("SELECT escrow_id FROM idempotency WHERE key = ?").get(key) as any)?.escrow_id;
  }
  remember(key: string, escrowId: string) {
    this.db.prepare("INSERT OR REPLACE INTO idempotency VALUES (?,?,?)").run(key, escrowId, Date.now());
  }

  // ------------------------------------------------------------- tasks
  saveTask(t: TaskRow) {
    this.db.prepare("INSERT OR REPLACE INTO tasks VALUES (?,?,?,?,?,?,?)").run(t.id, t.prompt, t.brain, t.status, t.result, t.createdAt, t.finishedAt);
  }
  task(id: string): TaskRow | undefined {
    const r: any = this.db.prepare("SELECT * FROM tasks WHERE id = ?").get(id);
    return r && { id: r.id, prompt: r.prompt, brain: r.brain, status: r.status, result: r.result, createdAt: r.created_at, finishedAt: r.finished_at };
  }
  tasks(limit = 50): TaskRow[] {
    return this.db.prepare("SELECT id FROM tasks ORDER BY created_at DESC LIMIT ?").all(limit).map((r: any) => this.task(r.id)!);
  }
}

function toEscrow(r: any): EscrowRow {
  return {
    id: r.id, taskId: r.task_id, seller: r.seller, resource: r.resource, amount: r.amount, status: r.status, deliverBy: r.deliver_by,
    reviewEndsAt: r.review_ends_at, receiptHash: r.receipt_hash, responseHash: r.response_hash, reason: r.reason, reasonHash: r.reason_hash,
    openTx: r.open_tx, settleTx: r.settle_tx, createdAt: r.created_at,
  };
}
