#!/usr/bin/env bash
set -euo pipefail

# The key difference with <<- (compared to just <<) is that it strips all leading tab characters from the input lines within the
# here document (heredoc). This is useful for indentation, allowing you to format your code nicely without affecting the actual
# input data.
#
# Single quotes (<<-'EOSQL') put the heredoc into literal mode. Bash passes everything inside to psql verbatim, which is ideal
# here because -v repl_pass="$REPLICATION_PASSWORD" already passes the variable safely into psql.
psql -v ON_ERROR_STOP=1 \
     --username "$POSTGRES_USER" \
     --dbname "$POSTGRES_DB" \
     -v repl_pass="$REPLICATION_PASSWORD" <<-'EOSQL'
  CREATE ROLE replication WITH REPLICATION LOGIN PASSWORD :'repl_pass';
EOSQL
