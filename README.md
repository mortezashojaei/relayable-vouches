# relayable-vouches

Draft ERC and reference implementation: a standard function through which a relayer can ask an
account to set [EIP-8151](https://github.com/ethereum/EIPs/blob/master/EIPS/eip-8151.md) vouches,
so contracts that verify signatures with `ecrecover` only keep working for accounts that have
migrated to post-quantum authorization.

- Specification: [`erc-draft_relayable_vouches.md`](erc-draft_relayable_vouches.md)
- Interface: [`src/IRelayableVouches.sol`](src/IRelayableVouches.sol)
- Reference implementation: [`src/RelayableVouches.sol`](src/RelayableVouches.sol)
- Devnet results: [`devnet/RESULTS.md`](devnet/RESULTS.md)

## How it works

```solidity
function vouch(Vouch[] calldata vouches, uint256 deadline, bytes calldata authorization) external;
```

Any caller can submit `vouch`. The account checks `authorization`, in its own post-quantum scheme,
over an EIP-712 message that binds the exact `(hash, v, r, s)` inputs, the account, the chain and a
deadline. It then writes the EIP-8151 vouch slot for each input. The vouches last until the end of
the transaction (or EIP-8141 frame), so the relayer can call `permit`, `receiveWithAuthorization`
and similar functions directly, keeping itself as the caller.

The account's own calls to `vouch` go through the same checks unless the account opts out by
overriding `_selfCallsSkipVouchAuthorization`, which it should do only if no session key, module or
executor can make it call itself.

## Tests

Requires [Foundry](https://getfoundry.sh) and Node.js 20 or later.

```bash
git clone --recurse-submodules https://github.com/mortezashojaei/relayable-vouches
cd relayable-vouches
forge test
```

The unit tests cover the ERC test vectors, authorization, binding to the inputs, account, chain and
deadline, `v` validation, the account's own calls in both modes, and ERC-165. The local EVM does not implement
EIP-8151, so the effect on `ecrecover` is tested on a devnet that does:

```bash
npm install
forge build
node devnet/run.mjs   # defaults to https://rpc.hegota-devnet-0.ethpandaops.io
```

The devnet runner places a migrated account (`0xef0101` delegation to `ExampleAccount`) and the
token fixtures with `eth_call` state overrides, then runs each relayer transaction through a batch
contract. It also checks that `vouchAuthorizationHash` matches viem's EIP-712 encoding.

`ExampleAccount` authorizes vouches with an ECDSA signature from a separate key, standing in for a
post-quantum scheme. Production accounts must not authorize vouches with a secp256k1 key.

## Related work

- [EIP-8151](https://github.com/ethereum/EIPs/blob/master/EIPS/eip-8151.md): restricted `ecrecover` and vouched signatures
- [Glaux `Glaux8151VouchModule`](https://github.com/glaux-eth/glaux/blob/main/src/modules/Glaux8151VouchModule.sol): a self-only, call-scoped vouch for one account implementation
- [pqai-signature-paths](https://github.com/mortezashojaei/pqai-signature-paths): which relayed signature paths settle for a migrated payer

## License

[CC0 1.0](LICENSE)
