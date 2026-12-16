---
title: Relayable Vouches for Restricted ecRecover
description: Lets any caller set EIP-8151 vouches on an account that has authorized them under its own scheme.
author: Morteza Shojaei (@mortezashojaei)
discussions-to: https://ethereum-magicians.org/t/erc-relayable-vouches-for-restricted-ecrecover/30788
status: Draft
type: Standards Track
category: ERC
created: 2026-12-15
requires: 165, 712, 1153, 8141, 8151
---

## Abstract

[EIP-8151](./eip-8151.md) makes `ecRecover` return empty output for an account whose code is neither empty nor an [EIP-7702](./eip-7702.md) delegation indicator, unless the account vouches for that exact input by writing a slot in its own transient storage. Only the account's code can write that slot. This ERC defines a standard function through which any caller, typically a relayer, can ask an account to set such vouches. The account sets them only after checking its own authorization over the exact inputs and a deadline. The vouches are meant to last until the end of the transaction, or of the current frame in an [EIP-8141](./eip-8141.md) frame transaction, so the relayer can then call contracts that verify signatures with `ecRecover` only, such as [ERC-2612](./eip-2612.md) `permit` and [ERC-3009](./eip-3009.md) implementations without an [ERC-1271](./eip-1271.md) path.

## Motivation

An account that migrates to post-quantum authorization in place, for example through an ECDSA-disabled delegation under [EIP-7851](./eip-7851.md), keeps its address. Under EIP-8151, signatures from its old secp256k1 key no longer make `ecRecover` return that address. For contracts that verify signatures with `ecRecover` only, the account's only way back is a vouch.

Many of these contracts are reached through relayers: gasless approvals with `permit`, ERC-3009 transfers, and payment protocols that settle such authorizations on the payer's behalf. In these flows the relayer sends the transaction and the payer's code does not run, so the payer cannot set a vouch. A wallet can expose an entrypoint that sets vouches on request, but if every wallet defines its own, a relayer cannot support migrated accounts in general.

This ERC defines that entrypoint once: its signature, the message the account authorizes, and how long the resulting vouches last. A relayer that supports it can serve any compliant account without knowing the account's authorization scheme.

## Specification

The key words "MUST", "MUST NOT", "REQUIRED", "SHALL", "SHALL NOT", "SHOULD", "SHOULD NOT", "RECOMMENDED", "NOT RECOMMENDED", "MAY", and "OPTIONAL" in this document are to be interpreted as described in [RFC 2119](https://www.rfc-editor.org/rfc/rfc2119) and [RFC 8174](https://www.rfc-editor.org/rfc/rfc8174).

### Interface

A compliant account MUST implement the following interface and MUST return `true` from [ERC-165](./eip-165.md) `supportsInterface` for its interface identifier, `0x2ce46907`.

```solidity
interface IRelayableVouches {
    struct Vouch {
        bytes32 hash;
        uint8 v;
        bytes32 r;
        bytes32 s;
    }

    function vouch(Vouch[] calldata vouches, uint256 deadline, bytes calldata authorization) external;

    function isVouched(bytes32 hash, uint8 v, bytes32 r, bytes32 s) external view returns (bool);

    function vouchAuthorizationHash(Vouch[] calldata vouches, uint256 deadline) external view returns (bytes32);
}
```

### Authorization message

The account authorizes the [EIP-712](./eip-712.md) typed data below. `vouchAuthorizationHash` MUST return its digest.

- Domain: `name` is `"RelayableVouches"`, `version` is `"1"`, `chainId` is the current chain id, and `verifyingContract` is the account's address. No `salt`. The domain MUST be computed with the account's address as observed at call time (`address(this)` in delegated code), not the address of the delegate implementation.
- Types:

```
VouchAuthorization(Vouch[] vouches,uint256 deadline)
Vouch(bytes32 hash,uint8 v,bytes32 r,bytes32 s)
```

The authorization scheme, and the encoding of `authorization`, are defined by the account.

### `vouch`

When `vouch` is called by any address other than the account itself, the account MUST revert if any of the following holds:

- `block.timestamp` is greater than `deadline`;
- `authorization` is not a valid authorization of `vouchAuthorizationHash(vouches, deadline)` under the account's scheme.

When `vouch` is called by the account itself, the account MAY skip both checks, but only if no party other than the account's owner can make the account call itself. An account that grants restricted execution rights, for example to session keys, modules, executors or guardians, MUST either prevent those rights from reaching `vouch` or apply both checks to its own calls as well. This condition cannot be checked on chain, so whoever deploys the account's code asserts it. Code that can gain such rights later, for example by installing modules, MUST NOT skip the checks.

For every element of `vouches`, in either case, the account MUST revert if `v` is neither 27 nor 28. Otherwise it MUST write a non-zero value, in its own transient storage ([EIP-1153](./eip-1153.md)), to the slot that EIP-8151 defines for that input:

```
slot = keccak256(VOUCH_PREFIX || hash || uint256(v) || r || s)
VOUCH_PREFIX = keccak256("EIP-8151 vouch")
```

where `||` is byte concatenation and every operand is 32 bytes.

`vouch` MUST NOT clear, or arrange to clear, the slots it writes. The account SHOULD NOT clear a slot written by `vouch` before the end of the transaction or, in an EIP-8141 frame transaction, the end of the frame. An empty `vouches` array is valid and sets nothing.

### `isVouched`

`isVouched` MUST return `true` if and only if the slot above holds a non-zero value for the given input at the time of the call.

### Authorization scheme

The account's authorization scheme MUST NOT accept signatures made with the secp256k1 key whose signatures are being vouched for.

### Relayer flow

This subsection is non-normative. A relayer that holds legacy signatures and an authorization for an account:

1. checks that the account supports the interface through ERC-165;
2. vouches for every `ecRecover` input that the transaction recovers for the account, including any signature check in the relayer's own contracts, not only the token's;
3. places `vouch` and every call that consumes the vouched signatures in one transaction or, in an EIP-8141 frame transaction, one frame;
4. simulates them together before submitting. Verifying a legacy signature off chain with ECDSA recovery alone succeeds even though the consuming call reverts without the vouch.

## Rationale

### Vouches last for the transaction

An alternative design scopes each vouch to a single call made by the account, for example a `vouchAndCall(hash, v, r, s, target, value, data)` that sets the vouch, calls `target` and clears it. That design does not cover relayed flows in which someone other than the account must be the caller:

- ERC-3009 `receiveWithAuthorization` requires the caller to be the payee. A call made through the account has the account as caller, so the payee cannot complete it.
- A solver or settlement contract that consumes the user's signature does so as the caller, often several calls deep. The signer does not choose that context when signing.

ECDSA signatures can be used in any call and any transaction, and applications rely on that. A vouch that lasts for the transaction keeps that property within the transaction while still binding to one exact input. The lifetime is the one EIP-8151 already gives transient storage, so nothing beyond the write is required of the account.

EIP-8151 recommends that an account clear a vouch after the call it was meant for. That fits vouches an account sets for its own calls, where it knows which call consumes the signature. In a relayed flow the account does not know which call will consume it, so this ERC relies on the transaction lifetime instead, and only recommends against clearing early.

### Callers and authorization

The relayer, not the account, sends the transaction, so `vouch` must accept calls from any address. The account still decides: it sets vouches only for inputs it has authorized. Leaving the authorization scheme to the account lets accounts use any post-quantum scheme, a multisig of keys, or, in a frame transaction, a `HASCLAIM` check against a `PROOF` frame of the same transaction, without changing this interface.

The account's own calls may skip the authorization check, because an account that has authorized an operation can already write its own transient storage directly. The intended self path in a frame transaction is a `SENDER` frame, whose caller is the account. The skip is conditional because a self-call is only as trustworthy as every party that can cause one. The reference implementation fixes the choice in an immutable set when the delegate is deployed, off unless the deployer opts in, so an account cannot keep the skip after its code changes without a new deployment.

### The message binds the exact inputs, the account, the chain and a deadline

EIP-8151 vouches for one exact `(hash, v, r, s)`. Binding the same tuple in the authorization means a vouch cannot be widened to a malleated signature or another signature over the same hash. The EIP-712 domain binds the account and the chain. The deadline limits how long an authorization can be used.

### No nonce

The authorization carries no nonce, and it can be submitted more than once before its deadline. Every submission vouches only for signatures the account has already approved. Repeated use of those signatures is governed by the contracts that consume them, exactly as for an ECDSA signature today. A nonce would serialize a relayer's submissions for an account and add state without preventing anything the consumers do not already prevent.

### Batching

`vouches` is an array, so one authorization can cover all the legacy signatures a transaction consumes, such as a `permit` and the order it funds.

### `ecRecover` from claims

The rationale of EIP-8141 sketches a possible later EIP in which `ecRecover`, given `r = 0` and a frame index in `s`, returns the signer of a `PROOF` frame claim over the same hash. That would let `ecRecover`-only contracts accept post-quantum signatures directly, without a vouch, and it suits relayers, since the proof travels in the relayer's frame transaction.

As sketched, it does not replace this ERC. For a post-quantum key it would return an address derived from the verifier and the key (the key's public key alias), not the address of an account that migrated in place, so a `permit` whose owner is that account would still fail. It also needs a frame transaction and a later EIP that has not been specified. If such an EIP ships and can recover the account's own address, relayers can use it where it applies. This interface stays useful for legacy transactions, and an account can already authorize a vouch with a `HASCLAIM` check against a `PROOF` frame.

### Not ERC-1271

Contracts that check signatures with ERC-1271 already work for a migrated account through its `isValidSignature`. This ERC is for contracts that check only with `ecRecover`, which cannot be changed.

## Backwards Compatibility

This ERC adds an interface to accounts and changes nothing for existing contracts. Contracts that verify signatures with `ecRecover` need no change: they recover the account's address while a vouch is set.

For an account that passes the EIP-8151 code check (empty code or an EIP-7702 delegation indicator), `ecRecover` already returns its address, and a vouch has no effect. Vouches have effect only while the `ecRecover` precompile exists. If secp256k1 signatures are retired and the precompile is removed, as proposed in [EIP-8425](./eip-8425.md), `vouch` remains callable but no longer restores any recovery.

## Test Cases

Account `0x00000000000000000000000000000000000aCC01`, chain id `1`, deadline `1800000060`, and two vouches:

| | `hash` | `v` | `r` | `s` |
|---|---|---|---|---|
| 0 | `keccak256("permit digest")` = `0xf6646dbd0d38b77c8050fa08415bd69cfe361f4f92db23f4db4febbf3c5e0ab3` | 27 | `0x00…01` | `0x00…02` |
| 1 | `keccak256("order digest")` | 28 | `0x00…03` | `0x00…04` |

| Value | Result |
|---|---|
| Domain separator | `0xc7968e9e915cabe3f0b801250c0f1d27b42a9ec84d5f6a63ac641163d462f54b` |
| `VouchAuthorization` struct hash | `0xe026e52cecfd3c0ad9f087af92cd821ff2aaa0d8065b4e6075c55ade9fa28cc1` |
| `vouchAuthorizationHash` | `0xc8ca30b624fe162c5e65e481d6e9ecfdd8eb38d0a4d417b956ae7c6efcda0b77` |
| EIP-8151 slot of vouch 0 | `0x4e51952d672fa0a6fec2f14abaf01e8fb0f10baa88fbe03e8d581bf714bf1d41` |

## Reference Implementation

```solidity
abstract contract RelayableVouches is IRelayableVouches {
    bytes32 internal constant VOUCH_PREFIX = keccak256("EIP-8151 vouch");

    bytes32 internal constant DOMAIN_TYPEHASH =
        keccak256("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)");
    bytes32 internal constant VOUCH_TYPEHASH = keccak256("Vouch(bytes32 hash,uint8 v,bytes32 r,bytes32 s)");
    bytes32 internal constant VOUCH_AUTHORIZATION_TYPEHASH = keccak256(
        "VouchAuthorization(Vouch[] vouches,uint256 deadline)Vouch(bytes32 hash,uint8 v,bytes32 r,bytes32 s)"
    );

    /// @dev Fixed at deployment. True only if no party with restricted execution rights can make
    /// an account running this code call itself.
    bool private immutable SELF_CALLS_SKIP_AUTHORIZATION;

    error VouchAuthorizationExpired(uint256 deadline);
    error InvalidVouchAuthorization();
    error InvalidVouchV(uint8 v);

    constructor(bool selfCallsSkipAuthorization) {
        SELF_CALLS_SKIP_AUTHORIZATION = selfCallsSkipAuthorization;
    }

    function vouch(Vouch[] calldata vouches, uint256 deadline, bytes calldata authorization) external {
        if (msg.sender != address(this) || !SELF_CALLS_SKIP_AUTHORIZATION) {
            if (block.timestamp > deadline) revert VouchAuthorizationExpired(deadline);
            if (!_isValidVouchAuthorization(vouchAuthorizationHash(vouches, deadline), authorization)) {
                revert InvalidVouchAuthorization();
            }
        }
        for (uint256 i; i < vouches.length; ++i) {
            Vouch calldata x = vouches[i];
            if (x.v != 27 && x.v != 28) revert InvalidVouchV(x.v);
            bytes32 slot = keccak256(abi.encodePacked(VOUCH_PREFIX, x.hash, uint256(x.v), x.r, x.s));
            assembly ("memory-safe") {
                tstore(slot, 1)
            }
        }
    }

    function isVouched(bytes32 hash, uint8 v, bytes32 r, bytes32 s) external view returns (bool vouched) {
        bytes32 slot = keccak256(abi.encodePacked(VOUCH_PREFIX, hash, uint256(v), r, s));
        assembly ("memory-safe") {
            vouched := iszero(iszero(tload(slot)))
        }
    }

    function vouchAuthorizationHash(Vouch[] calldata vouches, uint256 deadline) public view returns (bytes32) {
        bytes32[] memory hashes = new bytes32[](vouches.length);
        for (uint256 i; i < vouches.length; ++i) {
            Vouch calldata x = vouches[i];
            hashes[i] = keccak256(abi.encode(VOUCH_TYPEHASH, x.hash, x.v, x.r, x.s));
        }
        bytes32 structHash =
            keccak256(abi.encode(VOUCH_AUTHORIZATION_TYPEHASH, keccak256(abi.encodePacked(hashes)), deadline));
        bytes32 domainSeparator = keccak256(
            abi.encode(DOMAIN_TYPEHASH, keccak256("RelayableVouches"), keccak256("1"), block.chainid, address(this))
        );
        return keccak256(abi.encodePacked(hex"1901", domainSeparator, structHash));
    }

    function supportsInterface(bytes4 interfaceId) public view virtual returns (bool) {
        return interfaceId == type(IRelayableVouches).interfaceId || interfaceId == 0x01ffc9a7;
    }

    /// @dev MUST use a scheme that does not rely on the account's secp256k1 key.
    function _isValidVouchAuthorization(bytes32 digest, bytes calldata authorization)
        internal
        view
        virtual
        returns (bool);
}
```

## Security Considerations

### Strength of the authorization scheme

Once secp256k1 can be broken, the vouched ECDSA signature proves nothing: anyone who derives the old key can produce signatures that recover the account's address. The account's authorization is then the only thing standing between an attacker and every `ecRecover`-only contract that holds the account's assets or rights. It must use a scheme that does not rely on secp256k1, and it must never accept a signature from the account's old key.

### What an authorization grants

An authorization grants everything the vouched signatures grant, and its message shows only their hashes. Wallets SHOULD authorize a vouch only for signatures whose signed message they produced and displayed to the user. The authorization scheme SHOULD be domain-separated from the account's ERC-1271 signing and any other signing, so that no signature made for another purpose is a valid authorization.

### Restricted execution rights

If the account's own calls skip the authorization check, any party that can make the account call itself can set vouches. Session keys, modules, executors and guardians often can make the account call any target, which would make them full signers for every `ecRecover`-only contract. The Specification therefore makes the skip conditional, and the reference implementation leaves it off unless the delegate is deployed with it on.

### A vouch can be consumed by anyone in the same transaction

While a vouch is set, any contract called later in the same transaction (or frame) that recovers that exact input gets the account's address. This is the same exposure an ECDSA signature has today: whoever holds it can submit it. Contracts that consume signatures must keep their own replay protection.

### Authorizations can be observed and reused

An authorization in a pending transaction is public, and anyone can submit it in their own transaction before its deadline. Because it only vouches for signatures the account has already approved, this gives an observer no more than the signatures themselves already would. An observer can front-run the relayer, consume a `permit` first and make the relayer's transaction revert, which is the same griefing that exists for permits today. Accounts should choose short deadlines.

### Legacy keys

To produce a signature that a vouch can make effective, the account still needs its old secp256k1 key. The vouch, not that key, carries the authority, but wallets must keep the key out of any role that grants authority on its own, including the account's authorization scheme.

### Validation frames

EIP-8141 `VERIFY` frames run in a static context with empty transient storage, so a vouch cannot be set during validation, and a vouch from one frame does not reach the next. A relayer using a frame transaction must call `vouch` and the contracts that consume the signatures within the same frame.

## Copyright

Copyright and related rights waived via [CC0](../LICENSE.md).
