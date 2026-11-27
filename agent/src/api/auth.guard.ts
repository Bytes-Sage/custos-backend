import { CanActivate, ExecutionContext, Injectable, UnauthorizedException } from "@nestjs/common";
import { timingSafeEqual } from "node:crypto";
import { cfg } from "../config";

/** If API_TOKEN is set, actions that spend or change state need `Authorization: Bearer <token>`. Reads stay public. */
@Injectable()
export class ApiTokenGuard implements CanActivate {
  canActivate(ctx: ExecutionContext): boolean {
    const token = cfg.apiToken;
    if (!token) return true;
    const got = (ctx.switchToHttp().getRequest().headers.authorization ?? "").replace(/^Bearer\s+/i, "");
    const a = Buffer.from(got), b = Buffer.from(token);
    if (a.length !== b.length || !timingSafeEqual(a, b)) throw new UnauthorizedException("missing or wrong API token");
    return true;
  }
}
