# The model

Pi gets its model from Kei. A Kei model profile names an OpenAI-compatible
endpoint (a `/v1` base URL) and a default model. `./setup.sh` assigns the
profile you choose to the agent of its Kei installation:

```sh
kei model-profiles assign PROFILE --workspace WS --agent AGENT_ID
```

When Pi starts, kei-lime-pi asks kei-proxy for the assigned profile
(`KEI_PI_MODEL_PROFILE=1`, set by `start-pi`) and selects that endpoint and
model. If the profile cannot be read, Pi does not start; there is no
fallback model.

## Which profiles work

Only profiles with auth type `none`: an endpoint that needs no key, such as a
model server on your own network. `./setup.sh` refuses other profiles.
`start-pi` also sets `KEI_PI_MODEL_API_KEY=no-key`, so kei-proxy hands Pi the
endpoint and model only, never a key.

Create one:

```sh
kei model-profiles create --workspace WS --display-name local \
  --endpoint https://models.internal.example/v1 --default-model MODEL --auth-type none
kei model-profiles test local --workspace WS     # checks the endpoint's form only
```

The endpoint must be `https`, with a host and a path, nothing else.

## The sandbox can reach only this endpoint

The sandbox policy (`openshell/sandbox-policy.yaml`) lets Pi (`node`) make
two requests to the profile's host: `GET <base>/models` and
`POST <base>/chat/completions`. If the host has a private address (for
example a VPN or a tailnet), pass it so the policy allows it:

```sh
./setup.sh --model-allowed-ip 100.64.0.10/32
```

## Changing the model

- Same endpoint, other model: change the profile's default model
  (`kei model-profiles update PROFILE --workspace WS --default-model MODEL`).
  Pi uses it the next time it starts.
- Another profile or endpoint: the sandbox policy names the endpoint, so
  delete the sandbox and run setup with the new profile:

  ```sh
  openshell sandbox delete pi-agent
  ./setup.sh --profile NEW_PROFILE
  ```
