# rokbot-pilot

Bounded evaluation pilot for [hongfaqiu/rokbot](https://github.com/hongfaqiu/rokbot) (self-hosted Grok Bot deployment), run in GitHub Codespaces for development/testing purposes only.

Scope: build the Host + Box images, bootstrap the admin, connect a free OpenAI-compatible model, run two real chat rounds, verify restart persistence, and build the web client bundle. The codespace is stopped and deleted after evaluation; this is not a production deployment.

No secrets live in this repository. Model API keys are provided at runtime inside the codespace only.
