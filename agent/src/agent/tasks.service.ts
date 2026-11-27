import { Injectable, Logger } from "@nestjs/common";
import { randomUUID } from "node:crypto";
import { ActivityService, type TaskRow } from "../activity/activity.service";
import { BrainService } from "./brain.service";

/** Runs tasks one at a time (they share one wallet and one daily budget). */
@Injectable()
export class TasksService {
  private readonly log = new Logger("Tasks");
  private queue: Promise<unknown> = Promise.resolve();

  constructor(private readonly brain: BrainService, private readonly activity: ActivityService) {}

  submit(prompt: string): TaskRow {
    const t: TaskRow = { id: randomUUID(), prompt, brain: this.brain.kind, status: "queued", result: null, createdAt: Date.now(), finishedAt: null };
    this.activity.saveTask(t);
    this.queue = this.queue.then(() => this.execute(t)).catch(() => undefined);
    return t;
  }

  private async execute(t: TaskRow) {
    this.activity.saveTask({ ...t, status: "running" });
    this.activity.log({ taskId: t.id, kind: "task_started", message: `Task: "${t.prompt}" (brain: ${t.brain})` });
    try {
      const result = await this.brain.run(t.id, t.prompt);
      this.activity.saveTask({ ...t, status: "done", result, finishedAt: Date.now() });
      this.activity.log({ taskId: t.id, kind: "task_finished", message: result });
    } catch (e) {
      const msg = (e as Error).message.split("\n")[0];
      this.log.error(msg);
      this.activity.saveTask({ ...t, status: "failed", result: msg, finishedAt: Date.now() });
      this.activity.log({ taskId: t.id, kind: "task_failed", message: msg });
    }
  }
}
