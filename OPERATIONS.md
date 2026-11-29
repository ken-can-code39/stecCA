# StecCA operations

## Backup

Back up the PostgreSQL databases, CFSSL configuration, intermediate CA key, Lemur configuration, and encrypted `lemur_keys` storage. The root CA private key must remain offline and must not be included in routine server backups.

```bash
set -a; . ./database.env; set +a
mkdir -p /secure-backup/stecCA/$(date +%F)
pg_dump -h 127.0.0.1 -U "$POSTGRES_USER" -Fc cfssl > /secure-backup/stecCA/$(date +%F)/cfssl.dump
pg_dump -h 127.0.0.1 -U "$POSTGRES_USER" -Fc lemur > /secure-backup/stecCA/$(date +%F)/lemur.dump
 tar -C /etc -czf /secure-backup/stecCA/$(date +%F)/cfssl-config.tgz cfssl/certs/cfssl-config.json cfssl/certs/intermediate_ca.pem cfssl/certs/intermediate_ca-key.pem
 tar -C . -czf /secure-backup/stecCA/$(date +%F)/lemur-keys.tgz lemur_keys
```

Store backups encrypted, test restoration quarterly, and retain at least one offline copy.

## Restore

1. Stop CFSSL, OCSP, Lemur, and Nginx.
2. Restore PostgreSQL into empty databases with `pg_restore`.
3. Restore the intermediate certificate/key and configuration files with mode `0640` or stricter.
4. Restore `lemur_keys` with mode `0700`.
5. Run `goose ... status` and do not run migrations until the database backup is verified.
6. Start services and run `tests/smoke_cfssl.sh`.
7. Verify an existing certificate, a revoked certificate, CRL retrieval, and OCSP status.

Never restore the online root private key. Root signing is an offline ceremony.

## Upgrade runbook

1. Announce maintenance and freeze certificate issuance.
2. Record current Git commit, image digests, service versions, and database migration status.
3. Take and verify PostgreSQL and configuration backups.
4. Test the target versions in a disposable environment using the pinned Lemur, CFSSL, Goose, Python, Node, Go, PostgreSQL, Redis, and Nginx versions.
5. Run the CFSSL smoke test and exercise Lemur issuance, renewal, revocation, CRL, and OCSP workflows.
6. Stop the production stack and preserve the previous images and configuration.
7. Apply database migrations one step at a time; record output.
8. Deploy the new images and restart systemd services.
9. Run smoke tests and inspect logs for errors, SQL debug output, and OCSP failures.
10. Monitor certificate issuance and OCSP for at least one certificate lifetime interval.

### Rollback

Stop the new stack, restore the previous images/configuration, and restore the database backup only if migrations changed schema incompatibly. Do not roll back after issuing certificates unless the certificate database and signing state are restored consistently. Record the incident and rotate credentials if they were exposed.
