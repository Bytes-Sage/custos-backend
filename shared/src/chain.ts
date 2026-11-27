import { defineChain } from "viem";

/** QDay Aevum testnet. RPC can be overridden for a local anvil fork. */
export function aevumChain(rpcUrl = "https://rpc-test.qday.info", chainId = 44005) {
  return defineChain({
    id: chainId,
    name: chainId === 44005 ? "QDay Aevum Testnet" : `Custos local (${chainId})`,
    nativeCurrency: { name: "QDay", symbol: "tQDAY", decimals: 18 },
    rpcUrls: { default: { http: [rpcUrl] } },
    blockExplorers: { default: { name: "Aevum Explorer", url: "https://explorer-test.qday.info" } },
    testnet: true,
  });
}

export const EXPLORER = "https://explorer-test.qday.info";
export const txUrl = (hash: string) => `${EXPLORER}/tx/${hash}`;
export const addressUrl = (a: string) => `${EXPLORER}/address/${a}`;
