import { Module } from "@nestjs/common";
import { MandateModule } from "../mandate/mandate.module";
import { PaymentsModule } from "../payments/payments.module";
import { BrainService } from "./brain.service";
import { TasksService } from "./tasks.service";
import { ToolsService } from "./tools.service";

@Module({ imports: [MandateModule, PaymentsModule], providers: [ToolsService, BrainService, TasksService], exports: [ToolsService, BrainService, TasksService] })
export class AgentModule {}
