import "reflect-metadata";
import { Logger } from "@nestjs/common";
import { NestFactory } from "@nestjs/core";
import { loadEnv, cfg } from "./config";

async function bootstrap() {
  loadEnv();
  const { AppModule } = await import("./app.module");
  const app = await NestFactory.create(AppModule, { logger: ["log", "warn", "error"] });
  app.enableCors({ origin: (process.env.CORS_ORIGINS ?? "*").split(","), allowedHeaders: ["Content-Type", "Authorization"] });
  app.enableShutdownHooks();
  await app.listen(cfg.port);
  Logger.log(`Custos agent API on http://localhost:${cfg.port} (demo mode: ${cfg.demoMode})`, "Agent");
}
bootstrap().catch((e) => {
  console.error(e instanceof Error ? e.message : e);
  process.exit(1);
});
