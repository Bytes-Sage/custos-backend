import { Controller, Get, Inject, Query, Req, Res } from "@nestjs/common";
import type { Request, Response } from "express";
import { ChainService } from "./chain.service";
import { EscrowCheckService, PaymentError } from "./escrow-check.service";
import { SELLER_CONFIG, type SellerConfig } from "./config";
import { ESCROW_HEADER, paymentRequired } from "./x402";
import { fxRate, weather } from "./data";

/** good-data: always delivers, then proves it on-chain with markDelivered(keccak256(body)). */
@Controller()
export class GoodController {
  constructor(
    private readonly chain: ChainService,
    private readonly escrow: EscrowCheckService,
    @Inject(SELLER_CONFIG) private readonly cfg: SellerConfig,
  ) {}

  @Get("weather")
  getWeather(@Query("city") city = "Paris", @Req() req: Request, @Res() res: Response) {
    return this.sell(req, res, `3-day weather forecast for ${city}`, () => weather(city));
  }

  @Get("fx-rate")
  getFx(@Query("pair") pair = "EUR/USD", @Req() req: Request, @Res() res: Response) {
    return this.sell(req, res, `Live ${pair} exchange rate`, () => fxRate(pair));
  }

  private async sell(req: Request, res: Response, description: string, produce: () => Promise<unknown>) {
    const header = req.header(ESCROW_HEADER);
    if (!header) return res.status(402).json(paymentRequired(req, this.cfg, this.chain, this.escrow.price(), description));
    try {
      const { id } = await this.escrow.verify(header);
      await this.escrow.claim(id, async () => {
        const data = { seller: this.cfg.name, escrowId: id.toString(), data: await produce() };
        const body = Buffer.from(JSON.stringify(data));
        const { receiptHash, txHash } = await this.escrow.markDelivered(id, body);
        this.chain.log.log(`delivered escrow #${id} (${txHash})`);
        res.status(200).set({ "Content-Type": "application/json", "X-Custos-Receipt": receiptHash, "X-Custos-Delivery-Tx": txHash }).send(body);
      });
    } catch (e) {
      if (e instanceof PaymentError) return res.status(e.status).json({ error: e.message });
      this.chain.log.error(e);
      return res.status(502).json({ error: "delivery failed, escrow untouched; retry or let it refund" });
    }
  }
}
