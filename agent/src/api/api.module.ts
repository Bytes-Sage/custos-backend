import { Module } from "@nestjs/common";
import { AgentModule } from "../agent/agent.module";
import { KeeperModule } from "../keeper/keeper.module";
import { MandateModule } from "../mandate/mandate.module";
import { PaymentsModule } from "../payments/payments.module";
import { ApiController } from "./api.controller";

@Module({ imports: [AgentModule, KeeperModule, MandateModule, PaymentsModule], controllers: [ApiController] })
export class ApiModule {}
