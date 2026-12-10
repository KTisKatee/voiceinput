# Code signing

The build scripts sign with `SIGN_IDENTITY`. If it is not set, they use an
ad-hoc signature (`codesign -s -`), which needs no certificate and works on a
fresh clone.

An ad-hoc signature changes every time the binary changes, so macOS may ask
for Microphone, Input Monitoring and Accessibility again after a rebuild. If
that gets annoying, create your own self-signed identity once:

```bash
bash cert/make_cert.sh
SIGN_IDENTITY="VoiceInput Self-Signed" bash native/make_app.sh
```

`make_cert.sh` imports a new identity into your login keychain and leaves no
key or certificate in the repository. A self-signed identity keeps a stable
code identity only; it gives no Gatekeeper trust. Never commit a `.p12` or
private key.
