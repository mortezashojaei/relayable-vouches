// End-to-end check of relayable vouches against a devnet that implements EIP-7851 and EIP-8151.
//
// The payer holds an ECDSA-disabled delegation (0xef0101) to ExampleAccount. A relayer runs a
// batch in one transaction: the payer's `vouch`, then the token call that recovers the payer's
// legacy ECDSA signature. Every case is an eth_call with state overrides, executed by the devnet
// client with its own EIP-8151 ecrecover.
//
// Usage: forge build && node devnet/run.mjs [rpc-url]

import { readFileSync, writeFileSync } from "node:fs";
import {
  concat,
  createPublicClient,
  decodeErrorResult,
  encodeAbiParameters,
  encodeFunctionData,
  hashTypedData,
  http,
  keccak256,
  numberToHex,
  parseSignature,
} from "viem";
import { privateKeyToAccount } from "viem/accounts";

const RPC = process.argv[2] ?? "https://rpc.hegota-devnet-0.ethpandaops.io";
// The public devnet RPC is a proxy over several clients. RPC_UPSTREAM (for example "*geth*")
// pins every request to one client through the proxy's X-ERPC-Use-Upstream header.
const UPSTREAM = process.env.RPC_UPSTREAM;
const client = createPublicClient({
  transport: http(RPC, UPSTREAM ? { fetchOptions: { headers: { "X-ERPC-Use-Upstream": UPSTREAM } } } : {}),
});

// Public Foundry/Anvil development keys. Never use them for real funds.
const payer = privateKeyToAccount("0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80"); // legacy ECDSA key
const authorizer = privateKeyToAccount("0x5de4111afa1a4b94908f83103eb1f1706367c2e68ca870fc3fb9a804cdab365a"); // stands in for the PQ key
const stranger = privateKeyToAccount("0x7c852118294e51e653712a81e05800f419141751be58f605c371e15141b007a6");
const relayer = privateKeyToAccount("0x59c6995e998f97a5a0044966f0945389dc9e86dae88c7a8412f4603b6b78690d");

const ADDR = {
  permitToken: "0x00000000000000000000000000000000000a0001",
  receiveToken: "0x00000000000000000000000000000000000a0002",
  accountImpl: "0x00000000000000000000000000000000000d0001",
  batch: "0x00000000000000000000000000000000000b0001",
};

const AMOUNT = 1_000_000n;
const BALANCE = 10n ** 24n;
const NOW = BigInt(Math.floor(Date.now() / 1000));
const DEADLINE = NOW + 3600n;

const artifact = (file, name) => JSON.parse(readFileSync(`out/${file}/${name}.json`, "utf8"));
const ART = {
  account: artifact("ExampleAccount.sol", "ExampleAccount"),
  permitToken: artifact("Fixtures.sol", "PermitToken"),
  receiveToken: artifact("Fixtures.sol", "ReceiveAuthToken"),
  batch: artifact("Fixtures.sol", "Batch"),
};
const ERROR_ABI = [
  { type: "error", name: "Error", inputs: [{ name: "reason", type: "string" }] },
  ...Object.values(ART).flatMap((a) => a.abi.filter((x) => x.type === "error")),
];

// ---------------------------------------------------------------------------------------------
// Helpers

const word = (n) => numberToHex(n, { size: 32 });
const balanceSlot = (owner) => keccak256(encodeAbiParameters([{ type: "address" }, { type: "uint256" }], [owner, 0n]));
const runtimeCode = (creation) => client.request({ method: "eth_call", params: [{ data: creation }, "latest"] });

function describeRevert(error) {
  let data;
  error?.walk?.((e) => {
    if (typeof e?.data === "string" && e.data.startsWith("0x")) data = e.data;
    return false;
  });
  if (typeof data === "string" && data.length >= 10) {
    try {
      const d = decodeErrorResult({ abi: ERROR_ABI, data });
      return d.errorName === "Error" ? `"${d.args[0]}"` : d.errorName;
    } catch {
      return data.slice(0, 10);
    }
  }
  return (error?.shortMessage ?? String(error)).split("\n")[0];
}

const vrs = (sig) => {
  const { r, s, v, yParity } = parseSignature(sig);
  return { v: Number(v ?? 27n + BigInt(yParity)), r, s };
};

// ---------------------------------------------------------------------------------------------
// Code and state

const [chainId, clientVersion, blockNumber] = await Promise.all([
  client.getChainId(),
  client.request({ method: "web3_clientVersion" }),
  client.getBlockNumber(),
]);
console.log(`devnet  ${RPC}\nchainId ${chainId}\nclient  ${clientVersion}\nblock   ${blockNumber}\n`);

const code = {
  account: await runtimeCode(
    concat([
      ART.account.bytecode.object,
      encodeAbiParameters([{ type: "address" }, { type: "bool" }], [authorizer.address, false]),
    ]),
  ),
  permitToken: await runtimeCode(ART.permitToken.bytecode.object),
  receiveToken: await runtimeCode(ART.receiveToken.bytecode.object),
  batch: await runtimeCode(ART.batch.bytecode.object),
};

const stateOverride = [
  { address: ADDR.permitToken, code: code.permitToken, stateDiff: [{ slot: balanceSlot(payer.address), value: word(BALANCE) }] },
  { address: ADDR.receiveToken, code: code.receiveToken, stateDiff: [{ slot: balanceSlot(payer.address), value: word(BALANCE) }] },
  { address: ADDR.accountImpl, code: code.account },
  { address: ADDR.batch, code: code.batch },
  // The payer has migrated: ECDSA-disabled delegation (EIP-7851) to ExampleAccount.
  { address: payer.address, code: concat(["0xef0101", ADDR.accountImpl]) },
];

// ---------------------------------------------------------------------------------------------
// Legacy ECDSA signatures from the payer's old key

const permitTyped = {
  domain: { name: "Permit Token", version: "1", chainId, verifyingContract: ADDR.permitToken },
  types: {
    Permit: [
      { name: "owner", type: "address" },
      { name: "spender", type: "address" },
      { name: "value", type: "uint256" },
      { name: "nonce", type: "uint256" },
      { name: "deadline", type: "uint256" },
    ],
  },
  primaryType: "Permit",
  message: { owner: payer.address, spender: relayer.address, value: AMOUNT, nonce: 0n, deadline: DEADLINE },
};
const permitHash = hashTypedData(permitTyped);
const permitSig = vrs(await payer.signTypedData(permitTyped));
const permitCall = encodeFunctionData({
  abi: ART.permitToken.abi,
  functionName: "permit",
  args: [payer.address, relayer.address, AMOUNT, DEADLINE, permitSig.v, permitSig.r, permitSig.s],
});

// receiveWithAuthorization: the payee is the batch contract, which is also the caller.
const receiveMessage = {
  from: payer.address,
  to: ADDR.batch,
  value: AMOUNT,
  validAfter: 0n,
  validBefore: DEADLINE,
  nonce: keccak256("0x01"),
};
const receiveTyped = {
  domain: { name: "Receive Auth Token", version: "2", chainId, verifyingContract: ADDR.receiveToken },
  types: {
    ReceiveWithAuthorization: [
      { name: "from", type: "address" },
      { name: "to", type: "address" },
      { name: "value", type: "uint256" },
      { name: "validAfter", type: "uint256" },
      { name: "validBefore", type: "uint256" },
      { name: "nonce", type: "bytes32" },
    ],
  },
  primaryType: "ReceiveWithAuthorization",
  message: receiveMessage,
};
const receiveHash = hashTypedData(receiveTyped);
const receiveSig = vrs(await payer.signTypedData(receiveTyped));
const receiveCall = encodeFunctionData({
  abi: ART.receiveToken.abi,
  functionName: "receiveWithAuthorization",
  args: [...Object.values(receiveMessage), receiveSig.v, receiveSig.r, receiveSig.s],
});

// ---------------------------------------------------------------------------------------------
// Vouch authorizations (EIP-712, verifyingContract = the payer's account)

const vouchTypes = {
  VouchAuthorization: [
    { name: "vouches", type: "Vouch[]" },
    { name: "deadline", type: "uint256" },
  ],
  Vouch: [
    { name: "hash", type: "bytes32" },
    { name: "v", type: "uint8" },
    { name: "r", type: "bytes32" },
    { name: "s", type: "bytes32" },
  ],
};
const vouchTyped = (vouches, deadline) => ({
  domain: { name: "RelayableVouches", version: "1", chainId, verifyingContract: payer.address },
  types: vouchTypes,
  primaryType: "VouchAuthorization",
  message: { vouches, deadline },
});
const vouchCall = async (vouches, deadline, signer = authorizer) =>
  encodeFunctionData({
    abi: ART.account.abi,
    functionName: "vouch",
    args: [vouches, deadline, await signer.signTypedData(vouchTyped(vouches, deadline))],
  });

const permitVouch = { hash: permitHash, ...permitSig };
const receiveVouch = { hash: receiveHash, ...receiveSig };

// Cross-check: the contract's digest equals viem's EIP-712 encoding.
const onchainDigest = await client.readContract({
  address: payer.address,
  abi: ART.account.abi,
  functionName: "vouchAuthorizationHash",
  args: [[permitVouch, receiveVouch], DEADLINE],
  stateOverride,
});
const offchainDigest = hashTypedData(vouchTyped([permitVouch, receiveVouch], DEADLINE));
const digestsMatch = onchainDigest === offchainDigest;
console.log(`vouchAuthorizationHash matches viem EIP-712: ${digestsMatch}\n`);
if (!digestsMatch) throw new Error(`digest mismatch: ${onchainDigest} != ${offchainDigest}`);

// ---------------------------------------------------------------------------------------------
// Cases: each is one relayer transaction running a batch

const batch = (calls) =>
  encodeFunctionData({ abi: ART.batch.abi, functionName: "execute", args: [calls.map(([target, data]) => ({ target, data }))] });

async function run(calls) {
  try {
    await client.call({ account: relayer.address, to: ADDR.batch, data: batch(calls), stateOverride, gas: 5_000_000n });
    return "settles";
  } catch (error) {
    return `reverts: ${describeRevert(error)}`;
  }
}

const CASES = [
  ["`permit` without a vouch", [[ADDR.permitToken, permitCall]]],
  ["`vouch(permit signature)`, then `permit`", [
    [payer.address, await vouchCall([permitVouch], DEADLINE)],
    [ADDR.permitToken, permitCall],
  ]],
  ["`vouch(another signature)`, then `permit`", [
    [payer.address, await vouchCall([receiveVouch], DEADLINE)],
    [ADDR.permitToken, permitCall],
  ]],
  ["`vouch` authorized by a key the account does not accept, then `permit`", [
    [payer.address, await vouchCall([permitVouch], DEADLINE, stranger)],
    [ADDR.permitToken, permitCall],
  ]],
  ["`vouch` with an expired authorization, then `permit`", [
    [payer.address, await vouchCall([permitVouch], NOW - 3600n)],
    [ADDR.permitToken, permitCall],
  ]],
  ["`receiveWithAuthorization` (caller must be the payee) without a vouch", [[ADDR.receiveToken, receiveCall]]],
  ["`vouch(both signatures)`, then `permit`, then `receiveWithAuthorization`", [
    [payer.address, await vouchCall([permitVouch, receiveVouch], DEADLINE)],
    [ADDR.permitToken, permitCall],
    [ADDR.receiveToken, receiveCall],
  ]],
];

const rows = [];
for (const [label, calls] of CASES) {
  const result = await run(calls);
  rows.push(`| ${label} | ${result} |`);
  console.log(`${label}\n  ${result}`);
}

writeFileSync(
  "devnet/RESULTS.md",
  `# Devnet results

| | |
|---|---|
| RPC | ${RPC} |
| Chain id | ${chainId} |
| Client | \`${clientVersion}\` |
| Block | ${blockNumber} |
| Run at | ${new Date().toISOString()} |

The payer (\`${payer.address}\`) holds \`0xef0101 || ExampleAccount\`. Each case is one transaction
from the relayer (\`${relayer.address}\`) that runs the listed calls through a batch contract.

\`vouchAuthorizationHash\` computed on chain matches viem's EIP-712 encoding: ${digestsMatch}.

| Calls in one relayer transaction | Result |
|---|---|
${rows.join("\n")}
`,
);
console.log("\nWrote devnet/RESULTS.md");
