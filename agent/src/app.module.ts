import { Module } from "@nestjs/common";
import { ActivityModule } from "./activity/activity.module";
import { ApiModule } from "./api/api.module";
import { ChainModule } from "./chain/chain.module";

@Module({ imports: [ChainModule, ActivityModule, ApiModule] })
export class AppModule {}
