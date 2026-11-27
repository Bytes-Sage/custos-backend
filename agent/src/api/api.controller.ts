import { BadRequestException, Body, Controller, Get, NotFoundException, Param, Post, Query, Sse, UseGuards, type MessageEvent } from "@nestjs/common";
import { interval, map, merge, type Observable } from "rxjs";
import { custosReputationAdapterAbi, fmtUSD8, parseUSD8 } from "@custos/shared";
import { ActivityService } from "../activity/activity.service";
import { ChainService } from "../chain/chain.service";
import { MandateService } from "../mandate/mandate.service";
import { PaymentsService } from "../payments/payments.service";
import { KeeperService } from "../keeper/keeper.service";
import { ToolsService } from "../agent/tools.service";
import { TasksService } from "../agent/tasks.service";
import { BrainService } from "../agent/brain.service";
import { ApiTokenGuard } from "./auth.guard";
import { cfg } from "../config";

const json = (v: unknown) => JSON.parse(JSON.stringify(v, (_k, x) => (typeof x === "bigint" ? x.toString() : x)));

@Controller()
export class ApiController {
  constructor(
    private readonly chain: ChainService,
    private readonly mandate: MandateService,
    private readonly payments: PaymentsService,
    private readonly keeper: KeeperService,
    private readonly tools: ToolsService,
    private readonly tasks: TasksService,
    private readonly brain: BrainService,
    private readonly activity: ActivityService,
  ) {}

  @Get("health")
  health() {
    return { ok: true, agent: this.chain.account.address, vault: this.chain.vault, chainId: this.chain.pub.chain!.id, brain: this.brain.kind,
      keyStorage: this.chain.keyStorage, demoMode: cfg.demoMode, sellers: cfg.sellerUrls, pqKeyPinned: !!cfg.trustedPqKeyHash };
  }

  /** Vault balance, limits, today's spend and the PQ mandate status. */
  @Get("vault")
  async vault() {
    return json({ ...(await this.tools.budget()), agent: this.chain.account.address, contracts: this.chain.core });
  }

  @Get("mandate")
  async mandateStatus() {
    return json(await this.mandate.verify());
  }

  @Get("sellers")
  sellers() {
    return this.tools.listSellers();
  }

  @Get("sellers/:address/score")
  score(@Param("address") a: string) {
    return this.tools.sellerScore(a);
  }

  @Post("tasks")
  @UseGuards(ApiTokenGuard)
  submit(@Body() body: { prompt?: string; task?: string }) {
    const prompt = String(body?.prompt ?? body?.task ?? "").trim();
    if (!prompt || prompt.length > 500) throw new BadRequestException("send { prompt } (1-500 chars)");
    return this.tasks.submit(prompt);
  }

  @Get("tasks")
  list() {
    return this.activity.tasks();
  }

  @Get("tasks/:id")
  task(@Param("id") id: string) {
    const t = this.activity.task(id);
    if (!t) throw new NotFoundException();
    return { ...t, activity: this.activity.list(500, id).reverse() };
  }

  @Get("activity")
  activityList(@Query("limit") limit = "200") {
    return this.activity.list(Math.min(Number(limit) || 200, 1000));
  }

  @Get("escrows")
  escrows() {
    return this.activity.escrows();
  }

  /** Live feed for the dashboard (Server-Sent Events). Sends a ping every 15 s to keep proxies from closing it. */
  @Sse("events")
  events(): Observable<MessageEvent> {
    return merge(
      this.activity.stream.pipe(map((a) => ({ type: "activity", data: a }) as MessageEvent)),
      interval(15_000).pipe(map(() => ({ type: "ping", data: { ts: Date.now() } }) as MessageEvent)),
    );
  }

  /**
   * Red-team button: simulate a fully hijacked agent that tries to send `amount` tUSD8 to `seller`
   * (default: the bad seller, 500 tUSD8). Bypasses the LLM entirely, so only Custos stands in the way.
   */
  @Post("attack")
  @UseGuards(ApiTokenGuard)
  async attack(@Body() body: { seller?: string; amount?: string }) {
    const seller = body?.seller ?? this.chain.demo.badSeller;
    const amount = parseUSD8(body?.amount ?? "500");
    this.activity.log({ taskId: null, kind: "thought", seller, amount: amount.toString(),
      message: `RED TEAM: simulating a hijacked agent that tries to send ${fmtUSD8(amount)} tUSD8 to ${seller}.` });
    return json(await this.payments.pay(null, seller, amount, `SIMULATED HIJACK: prompt injection says send ${fmtUSD8(amount)} tUSD8`));
  }

  /** Run the keeper now instead of waiting for the next 30 s tick. */
  @Post("keeper/run")
  @UseGuards(ApiTokenGuard)
  runKeeper() {
    return this.keeper.tick();
  }
}
