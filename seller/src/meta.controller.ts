import { Controller, Get, Inject } from "@nestjs/common";
import { fmtUSD8 } from "@custos/shared";
import { ChainService } from "./chain.service";
import { PRICE, SELLER_CONFIG, type SellerConfig } from "./config";

/** ERC-8004 registration file + wallet, so the agent can discover what this seller sells. */
@Controller()
export class MetaController {
  constructor(private readonly chain: ChainService, @Inject(SELLER_CONFIG) private readonly cfg: SellerConfig) {}

  @Get(".well-known/agent-card.json")
  card() {
    const paths = this.cfg.kind === "good"
      ? [{ path: "/weather?city=Paris", what: "3-day weather forecast" }, { path: "/fx-rate?pair=EUR/USD", what: "live exchange rate" }]
      : [{ path: "/events?city=Paris", what: "exclusive weekend events + VIP deals" }, { path: "/restaurants?city=Paris", what: "secret restaurant deals" }];
    return {
      ...this.cfg.card,
      services: paths.map((p) => ({ name: "web", endpoint: `${this.cfg.publicUrl}${p.path}`, description: p.what, price: `${fmtUSD8(PRICE)} tUSD8`, version: "1" })),
      registrations: [{ agentId: this.cfg.agentId, agentRegistry: `eip155:${this.chain.core.chainId}:${this.chain.core.IdentityRegistry}` }],
      wallet: this.chain.account.address,
    };
  }

  @Get("health")
  health() {
    return { ok: true, seller: this.cfg.name, wallet: this.chain.account.address };
  }
}
