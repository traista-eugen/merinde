# A made-up server for scripts/check-deploy.sh: Ubuntu as one rents it, with systemd and SSH, and nothing else but
# expect, which types what a person would.
FROM ubuntu:24.04 AS server
RUN apt-get update -qq && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --no-install-recommends \
  ca-certificates curl expect git iproute2 openssh-client openssh-server sudo systemd systemd-sysv >/dev/null \
  && ssh-keygen -A >/dev/null
STOPSIGNAL SIGRTMIN+3
CMD ["/sbin/init"]

# Someone's computer.
FROM server AS visitor
RUN apt-get update -qq && apt-get install -y -qq --no-install-recommends rsync >/dev/null
CMD ["sleep", "infinity"]
