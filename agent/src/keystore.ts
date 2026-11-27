import { createCipheriv, createDecipheriv, randomBytes, randomUUID, scryptSync, pbkdf2Sync, timingSafeEqual } from "node:crypto";
import { bytesToHex, hexToBytes, keccak256, type Hex } from "viem";
import { privateKeyToAccount } from "viem/accounts";

/**
 * Web3 Secret Storage v3 keystore (same format as geth / `cast wallet import`), so the agent key is
 * never stored in plain text. scrypt + AES-128-CTR + keccak MAC.
 */
export interface KeystoreV3 {
  version: 3;
  id: string;
  address: string;
  crypto: {
    cipher: "aes-128-ctr";
    ciphertext: string;
    cipherparams: { iv: string };
    kdf: "scrypt" | "pbkdf2";
    kdfparams: Record<string, any>;
    mac: string;
  };
}

const strip = (h: string) => (h.startsWith("0x") ? h.slice(2) : h);

function deriveKey(password: string, c: KeystoreV3["crypto"]): Buffer {
  const p = c.kdfparams;
  const salt = Buffer.from(strip(p.salt), "hex");
  if (c.kdf === "scrypt") return scryptSync(password, salt, p.dklen, { N: p.n, r: p.r, p: p.p, maxmem: 256 * p.n * p.r + 1024 * 1024 });
  if (c.kdf === "pbkdf2") return pbkdf2Sync(password, salt, p.c, p.dklen, p.prf === "hmac-sha256" ? "sha256" : "sha512");
  throw new Error(`unsupported kdf ${c.kdf}`);
}

const mac = (dk: Buffer, ct: Buffer) => Buffer.from(hexToBytes(keccak256(Buffer.concat([dk.subarray(16, 32), ct]))));

export function decryptKeystore(ks: KeystoreV3, password: string): Hex {
  if (ks.version !== 3 || ks.crypto.cipher !== "aes-128-ctr") throw new Error("unsupported keystore");
  const dk = deriveKey(password, ks.crypto);
  const ct = Buffer.from(strip(ks.crypto.ciphertext), "hex");
  if (!timingSafeEqual(mac(dk, ct), Buffer.from(strip(ks.crypto.mac), "hex"))) throw new Error("wrong keystore password");
  const d = createDecipheriv("aes-128-ctr", dk.subarray(0, 16), Buffer.from(strip(ks.crypto.cipherparams.iv), "hex"));
  return bytesToHex(Buffer.concat([d.update(ct), d.final()]));
}

export function encryptKeystore(pk: Hex, password: string, n = 1 << 17): KeystoreV3 {
  const salt = randomBytes(32), iv = randomBytes(16);
  const kdfparams = { dklen: 32, n, r: 8, p: 1, salt: salt.toString("hex") };
  const dk = scryptSync(password, salt, 32, { N: n, r: 8, p: 1, maxmem: 256 * n * 8 + 1024 * 1024 });
  const c = createCipheriv("aes-128-ctr", dk.subarray(0, 16), iv);
  const ct = Buffer.concat([c.update(Buffer.from(hexToBytes(pk))), c.final()]);
  return {
    version: 3, id: randomUUID(), address: strip(privateKeyToAccount(pk).address).toLowerCase(),
    crypto: { cipher: "aes-128-ctr", ciphertext: ct.toString("hex"), cipherparams: { iv: iv.toString("hex") }, kdf: "scrypt", kdfparams, mac: mac(dk, ct).toString("hex") },
  };
}
