import { Injectable, Logger } from "@nestjs/common";
import { execFile } from "node:child_process";
import { mkdtempSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import path from "node:path";
import { promisify } from "node:util";
import { getAbiItem, keccak256, type Address, type Hex } from "viem";
import { custosVaultAbi, fmtUSD8 } from "@custos/shared";
import { ChainService, withRetry } from "../chain/chain.service";
import { cfg } from "../config";

const run = promisify(execFile);
const ZERO = `0x${"0".repeat(64)}` as Hex;
const MANDATE_SET = getAbiItem({ abi: custosVaultAbi, name: "MandateSet" });
const MAX_RANGE = 999n; // Aevum RPC: eth_getLogs max range 1000 blocks

export interface MandateView {
  vault: Address; agent: Address; token: Address; frozen: boolean;
  maxPerPayment: bigint; maxPerDay: bigint; expiry: bigint; minSellerScore: number; nonce: bigint;
  sellersHash: Hex; mandateHash: Hex; pqPublicKeyHash: Hex;
}

export interface MandateStatus {
  ok: boolean;
  reason: string;            // plain English
  mandateHash: Hex;
  nonce: string;
  pqPublicKeyHash: Hex;
  checkedAt: number;
  view?: MandateView;
  setInTx?: Hex;
}

/**
 * The agent's own guard, on top of the contract's: before EVERY payment it re-reads the live mandate from chain and
 * only pays if the owner's ML-DSA-65 (post-quantum) signature over exactly those rules is valid, made by the trusted key.
 * A mandate changed on-chain without a fresh PQ signature (e.g. a stolen ECDSA owner key) => the agent refuses to pay.
 */
@Injectable()
export class MandateService {
  private readonly log = new Logger("Mandate");
  private cache?: { key: string; status: MandateStatus };
  private logBlockHint = new Map<Hex, bigint>();

  constructor(private readonly chain: ChainService) {}

  async read(): Promise<MandateView> {
    const { pub, vault } = this.chain;
    const r = <T>(functionName: any) => withRetry(() => pub.readContract({ address: vault, abi: custosVaultAbi, functionName }) as Promise<T>);
    const [agent, token, frozen, maxPerPayment, maxPerDay, expiry, minSellerScore, nonce, sellersHash, mandateHash, pqPublicKeyHash] =
      await Promise.all([
        r<Address>("agent"), r<Address>("token"), r<boolean>("frozen"), r<bigint>("maxPerPayment"), r<bigint>("maxPerDay"),
        r<bigint>("expiry"), r<number>("minSellerScore"), r<bigint>("nonce"), r<Hex>("sellersHash"), r<Hex>("mandateHash"), r<Hex>("pqPublicKeyHash"),
      ]);
    return { vault, agent, token, frozen, maxPerPayment, maxPerDay, expiry: BigInt(expiry), minSellerScore: Number(minSellerScore), nonce, sellersHash, mandateHash, pqPublicKeyHash };
  }

  /** Called before every payment. Re-reads chain every time; re-runs ML-DSA verification whenever the mandate changes. */
  async verify(): Promise<MandateStatus> {
    const v = await this.read();
    const base = { mandateHash: v.mandateHash, nonce: v.nonce.toString(), pqPublicKeyHash: v.pqPublicKeyHash, checkedAt: Date.now(), view: v };
    const fail = (reason: string): MandateStatus => ({ ...base, ok: false, reason });

    if (v.mandateHash === ZERO) return fail("No active mandate: the owner revoked it or never set one.");
    if (v.agent.toLowerCase() !== this.chain.account.address.toLowerCase()) return fail(`This vault's agent is ${v.agent}, not this agent.`);
    if (cfg.trustedPqKeyHash && v.pqPublicKeyHash.toLowerCase() !== cfg.trustedPqKeyHash)
      return fail("Mandate was signed with an unknown post-quantum key, not the owner's trusted key.");

    const key = `${v.mandateHash}:${v.nonce}:${v.pqPublicKeyHash}`;
    if (this.cache?.key === key) return { ...this.cache.status, checkedAt: Date.now(), view: v };

    const ev = await this.findMandateSet(v.mandateHash, v.nonce);
    let status: MandateStatus;
    if (!ev) status = fail("Could not find the MandateSet event for the live mandate.");
    else if (keccak256(ev.pqPublicKey) !== v.pqPublicKeyHash) status = fail("Public key in the event does not match the vault's stored key hash.");
    else {
      const signed = {
        mandate: {
          chainId: String(this.chain.pub.chain!.id), vault: v.vault, agent: v.agent, token: v.token,
          maxPerPayment: v.maxPerPayment.toString(), maxPerDay: v.maxPerDay.toString(), expiry: Number(v.expiry),
          minSellerScore: v.minSellerScore, sellers: ev.sellers, nonce: v.nonce.toString(),
        },
        mandateHash: v.mandateHash, pqPublicKey: ev.pqPublicKey, pqPublicKeyHash: v.pqPublicKeyHash, pqSignature: ev.pqSignature, algorithm: "ML-DSA-65",
      };
      const res = await this.runVerifier(signed);
      status = res.ok
        ? { ...base, ok: true, reason: `ML-DSA-65 signature valid. Rules: max ${fmtUSD8(v.maxPerPayment)}/payment, ${fmtUSD8(v.maxPerDay)}/day, min seller score ${v.minSellerScore}.`, setInTx: ev.tx }
        : { ...fail(`Post-quantum signature check FAILED: ${res.detail}`), setInTx: ev.tx };
    }
    if (ev) this.cache = { key, status }; // never cache "event not found": the RPC may just be behind
    this.log.log(`${status.ok ? "VALID" : "INVALID"} mandate ${v.mandateHash.slice(0, 10)}… nonce ${v.nonce}: ${status.reason}`);
    return status;
  }

  private async runVerifier(signed: unknown): Promise<{ ok: boolean; detail: string }> {
    const dir = mkdtempSync(path.join(tmpdir(), "custos-mandate-"));
    const file = path.join(dir, "signed.json");
    try {
      writeFileSync(file, JSON.stringify(signed));
      const { stdout } = await run(cfg.pqBin, ["verify", "--signed", file], { timeout: 15_000 });
      return { ok: true, detail: stdout.trim() };
    } catch (e: any) {
      if (e.code === "ENOENT") return { ok: false, detail: `custos-pq binary not found at ${cfg.pqBin}` };
      return { ok: false, detail: (e.stderr || e.message || "").toString().trim() };
    } finally {
      rmSync(dir, { recursive: true, force: true });
    }
  }

  /** Scans backwards in 1000-block windows for MandateSet(mandateHash, nonce). */
  private async findMandateSet(mandateHash: Hex, nonce: bigint) {
    const { pub, vault, core } = this.chain;
    const latest = await withRetry(() => pub.getBlockNumber({ cacheTime: 0 }));
    const floor = BigInt(core.deployBlock);
    const hint = this.logBlockHint.get(mandateHash);
    const ranges: [bigint, bigint][] = [];
    if (hint !== undefined) ranges.push([hint, hint]);
    for (let to = latest; to >= floor; to -= MAX_RANGE + 1n) ranges.push([to - MAX_RANGE < floor ? floor : to - MAX_RANGE, to]);

    for (let i = 0; i < ranges.length; i += 6) {
      const batch = ranges.slice(i, i + 6);
      const results = await Promise.all(batch.map(([fromBlock, toBlock]) =>
        withRetry(() => pub.getLogs({ address: vault, event: MANDATE_SET, args: { mandateHash, nonce }, fromBlock, toBlock }))));
      for (const logs of results) {
        const l = logs.at(-1);
        if (l) {
          this.logBlockHint.set(mandateHash, l.blockNumber!);
          return { sellers: [...(l.args.sellers ?? [])] as Address[], pqPublicKey: l.args.pqPublicKey as Hex, pqSignature: l.args.pqSignature as Hex, tx: l.transactionHash as Hex };
        }
      }
    }
    return undefined;
  }

  last() { return this.cache?.status; }
}
