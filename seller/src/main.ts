import "reflect-metadata";
import { Logger, Module, type DynamicModule } from "@nestjs/common";
import { NestFactory } from "@nestjs/core";
import { loadEnv, sellerConfigs, SELLER_CONFIG, type SellerConfig } from "./config";
import { ChainService } from "./chain.service";
import { EscrowCheckService } from "./escrow-check.service";
import { GoodController } from "./good.controller";
import { BadController } from "./bad.controller";
import { MetaController } from "./meta.controller";

@Module({})
class SellerModule {
  static for(cfg: SellerConfig): DynamicModule {
    return {
      module: SellerModule,
      controllers: [MetaController, cfg.kind === "good" ? GoodController : BadController],
      providers: [{ provide: SELLER_CONFIG, useValue: cfg }, ChainService, EscrowCheckService],
    };
  }
}

async function bootstrap() {
  loadEnv();
  for (const cfg of sellerConfigs()) {
    const app = await NestFactory.create(SellerModule.for(cfg), { logger: ["log", "warn", "error"] });
    app.enableCors({ exposedHeaders: ["X-Custos-Receipt", "X-Custos-Delivery-Tx"] });
    await app.listen(cfg.port);
    Logger.log(`${cfg.name} listening on ${cfg.publicUrl} (agentId ${cfg.agentId})`, "Seller");
  }
}
bootstrap();
