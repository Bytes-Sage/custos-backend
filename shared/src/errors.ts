import { BaseError, ContractFunctionRevertedError, decodeErrorResult, type Hex } from "viem";
import { custosVaultAbi, custosEscrowAbi } from "./abi";
import { fmtUSD8 } from "./format";

export interface ExplainedError {
  name: string;           // Solidity error name, e.g. "OverPerPaymentCap"
  args: readonly unknown[];
  message: string;        // plain English for the dashboard
}

const short = (a: unknown) => (typeof a === "string" ? `${a.slice(0, 6)}…${a.slice(-4)}` : String(a));

/** Plain-English sentence for every Custos custom error. */
export function describe(name: string, args: readonly unknown[] = []): string {
  const a = args as any[];
  switch (name) {
    case "NotAgent": return "Blocked: only the vault's authorised agent key can spend.";
    case "Frozen": return "Blocked: this vault is frozen (by the owner or the guardian).";
    case "AlreadyFrozen": return "The vault is already frozen. Nothing changed.";
    case "NotOwnerOrGuardian": return "Only the owner or the guardian (the linked phone) can freeze this vault.";
    case "NoMandate": return "Blocked: there are no active spending rules (mandate revoked or never set).";
    case "MandateExpired": return "Blocked: the spending rules have expired. The owner must sign new ones.";
    case "ZeroAmount": return "Blocked: amount is zero.";
    case "OverPerPaymentCap": return `Blocked: ${fmtUSD8(a[0])} tUSD8 is over your per-payment limit of ${fmtUSD8(a[1])} tUSD8.`;
    case "OverDailyCap": return `Blocked: daily budget. Spent ${fmtUSD8(a[0])} of ${fmtUSD8(a[2])} tUSD8 today; ${fmtUSD8(a[1])} more would go over.`;
    case "SellerNotAllowed": return `Blocked: seller ${short(a[0])} is not on your allowlist.`;
    case "SellerReputationTooLow": return `Blocked: seller ${short(a[0])} has reputation ${a[1]}/100, below your minimum of ${a[2]}.`;
    case "NotSeller": return "Only the seller of this escrow can mark it delivered.";
    case "NotEscrowAgent": return "Only the agent that opened this escrow can confirm or reject it.";
    case "UnknownEscrow": return `Escrow #${a[0]} does not exist.`;
    case "BadStatus": return `Escrow #${a[0]} is not in the right state for this action (already settled?).`;
    case "DeliveryDeadlinePassed": return `Escrow #${a[0]}: the delivery deadline has passed.`;
    case "DeliveryDeadlineNotPassed": return `Escrow #${a[0]}: the seller still has time to deliver.`;
    case "ReviewWindowOpen": return `Escrow #${a[0]}: the review window is still open.`;
    case "ReviewWindowClosed": return `Escrow #${a[0]}: the review window has closed.`;
    default: return `Reverted: ${name}`;
  }
}

/** Turns a viem error (simulation or receipt) into a Custos error, if it is one. */
export function explainError(err: unknown): ExplainedError | undefined {
  if (err instanceof BaseError) {
    const revert = err.walk((e) => e instanceof ContractFunctionRevertedError) as ContractFunctionRevertedError | null;
    if (revert?.data?.errorName) return { name: revert.data.errorName, args: revert.data.args ?? [], message: describe(revert.data.errorName, revert.data.args ?? []) };
    const raw = (revert as any)?.raw as Hex | undefined;
    if (raw) return explainRevertData(raw);
  }
  return undefined;
}

export function explainRevertData(data: Hex): ExplainedError | undefined {
  for (const abi of [custosVaultAbi, custosEscrowAbi]) {
    try {
      const d = decodeErrorResult({ abi, data });
      return { name: d.errorName, args: d.args ?? [], message: describe(d.errorName, d.args ?? []) };
    } catch { /* try next */ }
  }
  return undefined;
}
