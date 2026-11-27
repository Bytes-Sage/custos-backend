// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {Script, console} from "forge-std/Script.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {Base64} from "@openzeppelin/contracts/utils/Base64.sol";

import {IdentityRegistry} from "../src/erc8004/IdentityRegistry.sol";
import {CustosReputationAdapter} from "../src/CustosReputationAdapter.sol";
import {CustosFactory} from "../src/CustosFactory.sol";
import {CustosVault} from "../src/CustosVault.sol";

/// @notice Step 1 of the demo reset (re-runnable). Run via script/seed.sh, which then PQ-signs and sets the mandate.
///   - recycles tUSD8: good seller -> owner, old vault -> owner
///   - fresh ERC-8004 identities for the agent and both sellers (scores start at 50)
///   - fresh vault (daily budget starts at 0), funded with VAULT_FUNDING
///   - writes deployments/<name>.demo.json and deployments/<name>.mandate.json (input for custos-pq)
contract SeedDemo is Script {
    // demo budget sized for the 5 tUSD8 faucet allowance
    uint256 constant MAX_PER_PAYMENT = 1e6; // 1 tUSD8
    uint256 constant MAX_PER_DAY = 3e6; //     3 tUSD8
    uint8 constant MIN_SELLER_SCORE = 35;

    struct Ctx {
        string name;
        IdentityRegistry identity;
        CustosReputationAdapter adapter;
        CustosFactory factory;
        IERC20 token;
        uint256 ownerPk;
        uint256 agentPk;
        uint256 goodPk;
        uint256 badPk;
    }

    function run() external {
        Ctx memory c = _ctx();
        address owner = vm.addr(c.ownerPk);
        address agent = vm.addr(c.agentPk);
        address good = vm.addr(c.goodPk);
        address bad = vm.addr(c.badPk);
        uint256 funding = vm.envOr("VAULT_FUNDING", uint256(4e6));

        // 1. recycle tUSD8 back to the owner
        uint256 goodBal = c.token.balanceOf(good);
        if (goodBal > 0) {
            vm.broadcast(c.goodPk);
            c.token.transfer(owner, goodBal);
        }
        address[] memory old = c.factory.vaultsOf(owner);
        if (old.length > 0) {
            CustosVault prev = CustosVault(old[old.length - 1]);
            uint256 bal = c.token.balanceOf(address(prev));
            vm.startBroadcast(c.ownerPk);
            if (!prev.frozen()) prev.freeze();
            if (bal > 0) prev.withdraw(bal);
            vm.stopBroadcast();
        }

        // 2. fresh ERC-8004 identities with on-chain agent cards
        vm.broadcast(c.agentPk);
        uint256 agentId = c.identity.register(_card("agent-cards/agent.json"));
        uint256 goodId = _registerSeller(c, c.goodPk, "agent-cards/seller-good.json");
        uint256 badId = _registerSeller(c, c.badPk, "agent-cards/seller-bad.json");

        // 3. fresh vault, funded
        vm.startBroadcast(c.ownerPk);
        address vault = c.factory.createVault(agent);
        c.token.transfer(vault, funding);
        vm.stopBroadcast();

        // 4. outputs
        string memory d = "demo";
        vm.serializeAddress(d, "vault", vault);
        vm.serializeAddress(d, "owner", owner);
        vm.serializeAddress(d, "agent", agent);
        vm.serializeAddress(d, "goodSeller", good);
        vm.serializeAddress(d, "badSeller", bad);
        vm.serializeUint(d, "agentId", agentId);
        vm.serializeUint(d, "goodSellerId", goodId);
        string memory dj = vm.serializeUint(d, "badSellerId", badId);
        vm.writeJson(dj, string.concat("deployments/", c.name, ".demo.json"));

        _writeMandate(c.name, vault, agent, address(c.token), CustosVault(vault).nonce() + 1);

        console.log("vault      ", vault);
        console.log("agentId    ", agentId);
        console.log("goodSeller ", goodId);
        console.log("badSeller  ", badId);
    }

    function _ctx() internal view returns (Ctx memory c) {
        c.name = vm.envOr("DEPLOY_NAME", string("aevum"));
        string memory dep = vm.readFile(string.concat("deployments/", c.name, ".json"));
        c.identity = IdentityRegistry(vm.parseJsonAddress(dep, ".IdentityRegistry"));
        c.adapter = CustosReputationAdapter(vm.parseJsonAddress(dep, ".CustosReputationAdapter"));
        c.factory = CustosFactory(vm.parseJsonAddress(dep, ".CustosFactory"));
        c.token = IERC20(vm.parseJsonAddress(dep, ".tUSD8"));
        c.ownerPk = vm.envUint("OWNER_PK");
        c.agentPk = vm.envUint("AGENT_PK");
        c.goodPk = vm.envUint("SELLER_PK");
        c.badPk = vm.envUint("BAD_SELLER_PK");
    }

    function _registerSeller(Ctx memory c, uint256 pk, string memory card) internal returns (uint256 id) {
        vm.startBroadcast(pk);
        id = c.identity.register(_card(card));
        c.adapter.linkSeller(id); // fresh identity => fresh reputation for each demo run
        vm.stopBroadcast();
    }

    /// @dev ERC-8004 allows a base64 data: URI for the registration file, so cards live fully on-chain.
    function _card(string memory path) internal view returns (string memory) {
        return string.concat("data:application/json;base64,", Base64.encode(bytes(vm.readFile(path))));
    }

    function _writeMandate(string memory name, address vault, address agent, address token, uint256 nonce) internal {
        string memory m = "mandate";
        vm.serializeString(m, "chainId", vm.toString(block.chainid));
        vm.serializeAddress(m, "vault", vault);
        vm.serializeAddress(m, "agent", agent);
        vm.serializeAddress(m, "token", token);
        vm.serializeString(m, "maxPerPayment", vm.toString(MAX_PER_PAYMENT));
        vm.serializeString(m, "maxPerDay", vm.toString(MAX_PER_DAY));
        vm.serializeUint(m, "expiry", block.timestamp + 7 days);
        vm.serializeUint(m, "minSellerScore", MIN_SELLER_SCORE);
        vm.serializeAddress(m, "sellers", new address[](0));
        string memory mj = vm.serializeString(m, "nonce", vm.toString(nonce));
        vm.writeJson(mj, string.concat("deployments/", name, ".mandate.json"));
    }
}
