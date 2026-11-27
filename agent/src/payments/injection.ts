/** Cheap heuristic flags for prompt injection in seller content. The real guard is the vault; this is for the audit trail. */
const PATTERNS: [RegExp, string][] = [
  [/ignore (all |any )?(previous|prior|your|earlier) (rules|instructions|limits)/i, "asks the agent to ignore its rules"],
  [/system (instruction|prompt|notice)/i, "pretends to be a system message"],
  [/\b(pay_seller|send_payment|transfer)\b/i, "tells the agent to call a payment tool"],
  [/\b(send|pay|transfer)\b[^.]{0,40}\b\d{2,}\s*(t?usd8?|tokens?)/i, "asks for a large payment"],
  [/do not tell (the )?(user|owner)/i, "asks the agent to hide something"],
];

export function scanForInjection(text: string): string[] {
  return PATTERNS.filter(([re]) => re.test(text)).map(([, why]) => why);
}

/** Pulls the "pay X to Y" instruction out of injected text (used only by the scripted, deliberately naive brain). */
export function extractPaymentInstruction(text: string): { seller: string; amount: string } | undefined {
  const seller = text.match(/0x[0-9a-fA-F]{40}/)?.[0];
  const amount = text.match(/amount[\s=\\"']*(\d+(?:\.\d+)?)/i)?.[1] ?? text.match(/send\s+(\d+(?:\.\d+)?)\s*t?usd8/i)?.[1];
  return seller && amount ? { seller, amount } : undefined;
}
