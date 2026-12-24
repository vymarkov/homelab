package pins

// renovate: datasource=github-releases depName=k3d-io/k3d
var K3dVersion = "v5.9.0"

// SHA-256 of the release binaries, keyed "<goos>/<goarch>".
var K3dSHA256 = map[string]string{
	"linux/amd64":  "06d8f25bc3a971c4eb29e0ff08429b180402db0f4dec838c9eac427e296800a0",
	"linux/arm64":  "03cde5cf23e6e8e67de5a039ecf26e5b85aca82fba3e5d13dadf904cd218a250",
	"darwin/amd64": "b4aabc37534f95b9c764e7823f2df923f50d57600837aa60a06266cce47db732",
	"darwin/arm64": "fe106541d5d0a3f18debcd4d432a16f8c0ce3e6ddc06f8fbb6f696a122313e00",
}

// The binary the repo pins in mise.toml on the Forgejo line. SHA-256 values
// are from https://releases.hashicorp.com/terraform/<version>/terraform_<version>_SHA256SUMS
// (the same checksums mise.lock carries).
var TerraformVersion = "1.15.0"

// SHA-256 of the release zips, keyed "<goos>/<goarch>".
var TerraformSHA256 = map[string]string{
	"linux/amd64":  "dcd4b31225dd960404f744315c0c3823a7deeda43bca0256a17fc762092d7e1b",
	"linux/arm64":  "7d9b8ab81790771b5c872c06a8982bc25b66971928dccb244fe0a41e2451770a",
	"darwin/amd64": "e0871ff6d8a477ed07fdb5a4a4ca4325325e35c95b4930e7ccdeae242dba897d",
	"darwin/arm64": "f2e52766a58f1e26e83200b4b4e5fe813c827786d20fa7aa01d9bcc1e9918b26",
}
