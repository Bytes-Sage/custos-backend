import type { Request } from "express";
import { fmtUSD8 } from "@custos/shared";
import type { ChainService } from "./chain.service";
import type { SellerConfig } from "./config";

export const ESCROW_HEADER = "x-custos-escrow";

/**
 * HTTP 402 body in the x402 "accepts" shape, with a Custos scheme:
 * instead of paying the seller directly, the buyer opens a CustosEscrow for payTo and retries with X-Custos-Escrow.
 */
export function paymentRequired(req: Request, cfg: SellerConfig, chain: ChainService, price: bigint, description: string) {
  return {
    x402Version: 1,
    error: "payment required",
    accepts: [
      {
        scheme: "custos-escrow",
        network: "qday-aevum-testnet",
        chainId: chain.pub.chain!.id,
        maxAmountRequired: price.toString(),
        asset: chain.core.tUSD8,
        payTo: chain.account.address,
        resource: `${cfg.publicUrl}${req.originalUrl}`,
        description,
        mimeType: "application/json",
        maxTimeoutSeconds: chain.core.deliveryWindow,
        extra: {
          escrow: chain.core.CustosEscrow,
          header: "X-Custos-Escrow",
          sellerAgentId: cfg.agentId,
          identityRegistry: chain.core.IdentityRegistry,
          price: `${fmtUSD8(price)} tUSD8`,
        },
      },
    ],
  };
}
