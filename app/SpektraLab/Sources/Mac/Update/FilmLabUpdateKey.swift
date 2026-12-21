//  FilmLabUpdateKey.swift — the public halves of the owner's update keys (Ed25519, base64, Sparkle's SUPublicEDKey
//  form). An update is accepted when any one of them verifies its archive. The private halves are made by
//  `tools/filmlab_update_key.swift generate` and stay in the owner's keychain and password manager, never here.
//  Empty: this build cannot update itself (检查更新 says so, and the launch's check does not run).
//
//  2026-12-19: the 2.x key (k8KymbIE…, 2.6.0–2.8.2) was lost: its private half lived only in the login keychain of a
//  Mac that has since been returned. It is no longer trusted, since someone else may now hold it. People on 2.8.2 or
//  earlier download the first release with these keys by hand, once. Two keys from now on, so one lost key never
//  strands anyone again:
//  - first: the main key ("FilmLab" in the keychain), which signs releases (tools/filmlab_release.sh).
//  - second: the spare ("FilmLab-spare"), kept in the owner's password manager; it signs only if the main key is lost,
//    and the release that uses it drops the main key and adds a new spare.

enum FilmLabUpdateKey {
    static let publicKeys = [
        "rGR0engfGTLjpH62gH4tynvFJsMNA1TEFWe8Ii2BLQ4=",
        "k74yBufoOPUIvcEFz/9eaioWg/nB/fZMqO573t/EkYI=",
    ]
}
