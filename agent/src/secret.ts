import { readFileSync } from "node:fs";

/** Reads a secret from ENV, ENV_FILE (docker secrets), or a hidden TTY prompt. */
export async function readSecret(name: string, prompt: string): Promise<string> {
  if (process.env[name]) return process.env[name]!;
  const file = process.env[`${name}_FILE`];
  if (file) return readFileSync(file, "utf8").trim();
  if (!process.stdin.isTTY) throw new Error(`${name} not set and no TTY to ask for it`);
  return askHidden(prompt);
}

export function askHidden(prompt: string): Promise<string> {
  return new Promise((resolve, reject) => {
    const stdin = process.stdin;
    process.stdout.write(prompt);
    stdin.setRawMode(true);
    stdin.resume();
    stdin.setEncoding("utf8");
    let s = "";
    const onData = (ch: string) => {
      for (const c of ch) {
        if (c === "\r" || c === "\n") { done(); return resolve(s); }
        if (c === "\u0003") { done(); return reject(new Error("cancelled")); }
        if (c === "\u007f") s = s.slice(0, -1); else s += c;
      }
    };
    const done = () => { stdin.setRawMode(false); stdin.pause(); stdin.off("data", onData); process.stdout.write("\n"); };
    stdin.on("data", onData);
  });
}
