# Devnet results

| | |
|---|---|
| RPC | https://rpc.hegota-devnet-0.ethpandaops.io |
| Chain id | 705632405 |
| Client | `ethrex/v33.0.0-hegota-devnet-0-0972f6abe56973b7289955389346fa4cb6d45eec/x86_64-unknown-linux-gnu/rustc-v1.102.0-nightly` |
| Block | 17718 |
| Run at | 2026-12-16T22:32:19.948Z |

The payer (`0xf39Fd6e51aad88F6F4ce6aB8827279cffFb92266`) holds `0xef0101 || ExampleAccount`. Each case is one transaction
from the relayer (`0x70997970C51812dc3A010C7d01b50e0d17dc79C8`) that runs the listed calls through a batch contract.

`vouchAuthorizationHash` computed on chain matches viem's EIP-712 encoding: true.

| Calls in one relayer transaction | Result |
|---|---|
| `permit` without a vouch | reverts: ECDSAInvalidSignature |
| `vouch(permit signature)`, then `permit` | settles |
| `vouch(another signature)`, then `permit` | reverts: ECDSAInvalidSignature |
| `vouch` authorized by a key the account does not accept, then `permit` | reverts: InvalidVouchAuthorization |
| `vouch` with an expired authorization, then `permit` | reverts: VouchAuthorizationExpired |
| `receiveWithAuthorization` (caller must be the payee) without a vouch | reverts: ECDSAInvalidSignature |
| `vouch(both signatures)`, then `permit`, then `receiveWithAuthorization` | settles |
