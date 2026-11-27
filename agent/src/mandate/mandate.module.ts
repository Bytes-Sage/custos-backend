import { Module } from "@nestjs/common";
import { MandateService } from "./mandate.service";

@Module({ providers: [MandateService], exports: [MandateService] })
export class MandateModule {}
