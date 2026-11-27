import { Module } from "@nestjs/common";
import { ScheduleModule } from "@nestjs/schedule";
import { PaymentsModule } from "../payments/payments.module";
import { KeeperService } from "./keeper.service";

@Module({ imports: [ScheduleModule.forRoot(), PaymentsModule], providers: [KeeperService], exports: [KeeperService] })
export class KeeperModule {}
