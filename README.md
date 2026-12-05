# keycloak-email-2fa

The email one-time-code (OTP) step of the Social Rivals Keycloak login.

It is [mesutpiskin/keycloak-2fa-email-authenticator](https://github.com/mesutpiskin/keycloak-2fa-email-authenticator),
pinned as a git submodule in `upstream/`, plus our own fixes in `patches/`.
`build.sh` builds one provider jar from the two.

## Layout

| Path | What |
|---|---|
| `upstream/` | Upstream plugin, pinned to a release tag (currently `v26.7.2`). Never edited in place. |
| `upstream.ref` | The same pinned commit as `<sha> <tag>`. Lets a checkout without nested submodules (e.g. Dokploy) download exactly that commit; `build.sh` fails if it disagrees with `upstream/`. |
| `patches/` | Our fixes, applied in file-name order on top of `upstream/`. |
| `build.sh` | Copies the pinned upstream tree to `build/src`, applies the patches, builds with Maven. |
| `dist/` | Build output: `keycloak-email-2fa.jar` (git-ignored). |

## Build

```bash
./build.sh                       # -> dist/keycloak-email-2fa.jar
./build.sh --out ../../providers # also copy it into the Keycloak providers folder
./build.sh --test                # run upstream's unit tests too
KEYCLOAK_VERSION=26.8.2 ./build.sh
```

The script uses a local `mvn` + `java` (Java 21+) when present, otherwise the
`maven:3.9-eclipse-temurin-21` Docker image (`--docker` forces Docker).
`KEYCLOAK_VERSION` must match the Keycloak server image.

## Our patches

| Patch | Why |
|---|---|
| 0001 expired code sends a new one | Upstream kept an expired code in the session: every later attempt, even with the right code, failed as "expired" until the user found Resend. Now a fresh code is sent and the user is told so; it is not counted as a failed login. |
| 0002 ignore all whitespace | Codes pasted from the email or typed as `123 456` failed. |
| 0003 real lockout message | A brute-force-locked user saw "invalid access code" for a correct code (upstream's override no longer matches Keycloak 26.5+'s method, and Keycloak puts the error on a `username` field this form does not have). Now Keycloak's "account temporarily disabled" message shows under the code field. |
| 0004 show email send failures | If the email could not be sent, the form still asked for a code that never arrived. Now an error is shown and no code is stored, so a reload or Resend tries again. |

## Updating upstream

```bash
git -C upstream fetch --tags
git -C upstream checkout vX.Y.Z
echo "$(git -C upstream rev-parse HEAD) vX.Y.Z" > upstream.ref
./build.sh --test                # fails clearly if a patch no longer applies
git add upstream upstream.ref && git commit -m "Bump upstream to vX.Y.Z"
```

If a patch no longer applies, rebuild it:

```bash
git clone upstream /tmp/email-2fa && cd /tmp/email-2fa && git checkout vX.Y.Z
git am --3way /path/to/keycloak-email-2fa/patches/*.patch   # resolve conflicts
git format-patch --no-signature --zero-commit -o /path/to/keycloak-email-2fa/patches vX.Y.Z
```

The same workflow adds a new patch: commit the change on top of the tag in such
a clone and re-run `git format-patch`.

## Keycloak setup notes (upstream 26.7+)

- Use **`email-authenticator-no-enrollment`** ("Email Authenticator", no enrolment)
  in the login flows. The plain `email-authenticator` now applies only to users
  who enrolled through its required action, and Keycloak treats a REQUIRED step a
  user is not enrolled in as passed: users would log in **without** an email code.
- The login page template is `email-code-form.ftl` and the email template is
  `code-email.ftl` (`ttl` in seconds); our theme provides both.
