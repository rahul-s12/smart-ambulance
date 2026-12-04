# EMQX Cloud setup

Use an EMQX Cloud deployment managed in the web console as the project broker.
The cloud subscriber and phone telemetry publisher use MQTT over TLS. The phone uses HTTP for trip and location requests. See [the app setup](../app/README.md#ble-telemetry-upload) for phone credentials and build configuration.

## Create and secure the deployment

1. Sign in to the [EMQX Cloud console](https://cloud.emqx.com/) and create a
   project and a Serverless deployment. Review its region, quota and pricing
   before creating it.
2. On the deployment's Overview page, copy the broker **Address** and the
   MQTT over TLS port. Serverless uses port `8883` by default. Use the host
   exactly as provided rather than substituting a custom DNS alias.
3. Under **Access Control → Authentication**, create separate username/password
   credentials for the cloud subscriber and each phone gateway. These
   are MQTT client credentials, separate from your console login.
4. Under **Access Control → Authorization**, create topic rules and set the
   no-match action to deny. Apply the permissions in the table below, and test
   that each gateway is denied access to other gateways' topics. Only the cloud
   subscriber may publish acknowledgements. If the deployment plan does not
   support enforcing these rules, do not use it for real telemetry.

See EMQX's [Serverless deployment guide](https://docs.emqx.com/en/cloud/latest/create/serverless.html),
[authentication guide](https://docs.emqx.com/en/cloud/latest/deployments/auth_overview.html),
and [authorization guide](https://docs.emqx.com/en/cloud/latest/deployments/authz_overview.html).

## Connect the Node backend

In the existing `cloud/.env`, set these values using the deployment's actual
host and the cloud subscriber's MQTT credentials:

```env
MQTT_URL=mqtts://YOUR_EMQX_HOST:8883
MQTT_USERNAME=YOUR_CLOUD_MQTT_USERNAME
MQTT_PASSWORD=YOUR_CLOUD_MQTT_PASSWORD
```

Remove or comment out `MQTT_ALLOW_INSECURE` for the hosted deployment. Restart
the backend with `npm start` and check the health endpoint in another PowerShell window:

```powershell
Invoke-RestMethod http://localhost:3000/health
```

The returned
`mqtt.configured`, `mqtt.connected` and `mqtt.subscribed` fields should all be
`true`. If the connection fails, check the broker host, port, client credentials,
subscription permissions and your network. The client uses Node's normal TLS
certificate verification; do not disable it. If your environment requires a
separate CA certificate, configure Node's trust store as appropriate before
starting the backend.

The HTTP ingestion token `TELEMETRY_INGEST_TOKEN` is separate from EMQX
credentials. Keep both in your local `.env`; do not paste passwords into chat or
commit them. `mqtt.connected` and `mqtt.subscribed` confirm broker connectivity,
not end-to-end telemetry delivery.

## MQTT topic permissions

For a gateway named `phone-1`, use the following rules:

| Client | Action | Topic filter |
| --- | --- | --- |
| Cloud subscriber | Subscribe | `smart-ambulance/v1/gateways/+/observations` |
| Cloud subscriber | Publish | `smart-ambulance/v1/gateways/+/acknowledgements` |
| `phone-1` | Publish | `smart-ambulance/v1/gateways/phone-1/observations` |
| `phone-1` | Subscribe | `smart-ambulance/v1/gateways/phone-1/acknowledgements` |

The broker authenticates and authorizes gateway topics. The backend currently
does not verify that a gateway is entitled to a particular ambulance or trip.
Use only test data until identity and access are integrated end to end.

## Optional: self-hosted local broker

The repository also includes an optional Docker Compose broker bound only to
this computer. It is not required for the hosted EMQX Cloud deployment.

## Start a local broker

Install and start Docker Desktop with Linux containers, then from `cloud/` run:

```powershell
docker compose -f compose.emqx.yml up -d
docker compose -f compose.emqx.yml ps
```

The Compose file pins EMQX 6.3.2, publishes MQTT on `127.0.0.1:1883` and its
management dashboard on `127.0.0.1:18083`, and stores broker data in a named
Docker volume. The volume preserves broker configuration across restarts; do
not remove it if its users or authorization rules need to be retained. This
setup is for development and has not been configured for external access.

Open `http://localhost:18083`. Follow the dashboard's initial administrator
setup and change any default administrator credentials. Dashboard accounts
and MQTT client accounts are separate.

## Configure clients and permissions

In the EMQX dashboard, create password-based authentication using the built-in
database and add separate client accounts for the cloud service and each phone.
Create a built-in database authorizer and explicit rules with default/no-match
set to deny. The permissions below are needed for a gateway named `phone-1`:

| Client | Action | Topic filter |
| --- | --- | --- |
| Cloud subscriber | Subscribe | `smart-ambulance/v1/gateways/+/observations` |
| Cloud subscriber | Publish | `smart-ambulance/v1/gateways/+/acknowledgements` |
| `phone-1` | Publish | `smart-ambulance/v1/gateways/phone-1/observations` |
| `phone-1` | Subscribe | `smart-ambulance/v1/gateways/phone-1/acknowledgements` |

Use EMQX authorization rules to ensure only the cloud service can publish
acknowledgements, and that a phone cannot use another phone's topics. Verify
unmatched access is denied and that no other permissive rule overrides the
policy. Do not mark gateway accounts as superusers. Phone identities and topic
authorization are broker responsibilities; the server does not verify that a
gateway is entitled to a particular ambulance or trip.

The broker's dashboard administrator credentials must not be used as MQTT
credentials. Keep all passwords out of Git.

## Connect the Node backend to the optional local broker

Add these values to the existing `cloud/.env`, using the cloud MQTT client
account created in EMQX:

```env
MQTT_URL=mqtt://127.0.0.1:1883
MQTT_USERNAME=cloud-subscriber
MQTT_PASSWORD=<your-cloud-client-password>
MQTT_ALLOW_INSECURE=true
```

Restart the backend with `npm start`, then check its MQTT connection:

```powershell
Invoke-RestMethod http://localhost:3000/health
```

The `mqtt` object should show `configured`, `connected` and `subscribed` as
`true`. If not, check the broker logs with
`docker compose -f compose.emqx.yml logs emqx`, verify the client credentials and check that the cloud subscriber
is authorized to subscribe to the wildcard topic above. `configured` alone
does not mean the connection or subscription succeeded.

The localhost broker uses unencrypted MQTT. For access from the ambulance
phone or a deployed service, configure EMQX TLS and individual client
credentials/ACLs, use `mqtts://` and leave `MQTT_ALLOW_INSECURE` unset. Do not
simply expose the development listener to an untrusted network.

See the [EMQX Docker installation guide](https://docs.emqx.com/en/emqx/latest/get-started/deploy/install-docker.html),
[built-in authentication](https://docs.emqx.com/en/emqx/latest/guides/access-control/authn/mnesia.html),
and [built-in authorization](https://docs.emqx.com/en/emqx/latest/guides/access-control/authz/mnesia.html).
