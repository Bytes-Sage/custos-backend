import { Module } from "@nestjs/common";
import { MandateModule } from "../mandate/mandate.module";
import { PaymentsService } from "./payments.service";

@Module({ imports: [MandateModule], providers: [PaymentsService], exports: [PaymentsService] })
export class PaymentsModule {}
