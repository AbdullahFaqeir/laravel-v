#!/bin/sh
# Runs every test: the framework's, the starter application's, the
# database suites, the sample package's, and the spikes.
#
# The database suites run on SQLite always, and on each server whose URL
# is set (any database of a server whose user may create databases):
#
#   LARAVEL_TEST_POSTGRES_URL=postgres://postgres@127.0.0.1:5432/laravel
#   LARAVEL_TEST_MYSQL_URL=mysql://root@127.0.0.1:3306/laravel
#   LARAVEL_TEST_MARIADB_URL=mariadb://root@127.0.0.1:3307/laravel
#
# The Redis tests run when these name a server, and a cluster's node:
#
#   LARAVEL_TEST_REDIS_URL=redis://127.0.0.1:6379
#   LARAVEL_TEST_REDIS_CLUSTER_URL=redis://127.0.0.1:7000
#
# The SQS tests run on a fake SQS of laravel.sqstest, or on an emulator
# such as ElasticMQ when this names its endpoint:
#
#   LARAVEL_TEST_SQS_URL=http://127.0.0.1:9324
set -e
cd "$(dirname "$0")"
(cd laravel && v -W test .)
(cd starter && v -W test tests)
(cd dbtests && v -W test .)
(cd sample && v -W test tests)
./spikes/run.sh
