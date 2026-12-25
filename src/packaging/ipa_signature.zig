/// What signs a bundle, as `IpaRun` hands it to the signing tool's signer: an
/// identity's files, a store, or neither for ad hoc.
pub const IpaSignature = struct {
    const Self = @This();
    /// The bundle, signed in place.
    app: []const u8,
    /// Its bundle identifier, which names the token a store is read with.
    identifier: []const u8 = "",
    /// The identity's certificate; empty for ad hoc, or with `store`.
    certificate: []const u8 = "",
    /// Whether `certificate` is PEM rather than DER.
    certificate_is_pem: bool = false,
    /// The identity's key, PKCS#8 PEM; empty with `certificate`.
    key: []const u8 = "",
    /// The provisioning profile, already in the bundle, to check against the identity; empty for none, or with `store`.
    profile: []const u8 = "",
    /// The entitlements signed in; empty for none.
    entitlements: []const u8 = "",
    /// The zigsecrets store the identity and profile are read from; empty for none.
    store: []const u8 = "",
    /// With `store`: the development identity and profile.
    development: bool = false,
    /// With `store`: the app is uploaded once packed, so the owner is asked to approve both, and the upload's key is read too.
    upload: bool = false,
};
