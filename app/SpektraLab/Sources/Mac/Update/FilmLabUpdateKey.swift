//  FilmLabUpdateKey.swift — the public half of the owner's update key (Ed25519, base64, Sparkle's SUPublicEDKey form).
//  Written by `tools/filmlab_update_key.sh`; the private half stays in the owner's login keychain, never here.
//  Empty: this build cannot update itself (检查更新 says so, and the launch's check does not run).

enum FilmLabUpdateKey {
    static let publicKey = "k8KymbIEXT7FxQVgd3F49gTN+QCjKesTxIffOPBAKjs="
}
