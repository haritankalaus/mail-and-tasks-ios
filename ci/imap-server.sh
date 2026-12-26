#!/bin/bash
# Starts a throwaway IMAP server on this machine and fills it with sample mail. For tests only.
set -e
dir=$(mktemp -d); chmod 755 "$dir"; mkdir -m 777 "$dir/mail"
cat > "$dir/dovecot.conf" <<CONF
protocols = imap
listen = 127.0.0.1
base_dir = $dir/run
log_path = $dir/log
ssl = no
disable_plaintext_auth = no
mail_location = maildir:$dir/mail/%u
first_valid_uid = 1
passdb {
  driver = static
  args = password=secret
}
userdb {
  driver = static
  args = uid=mail gid=mail home=$dir/mail/%u
}
service imap-login {
  inet_listener imap {
    port = 10143
  }
}
namespace inbox {
  inbox = yes
  mailbox Corbeille {
    auto = create
    special_use = \Trash
  }
  mailbox Archive {
    auto = create
    special_use = \Archive
  }
}
CONF
sudo dovecot -c "$dir/dovecot.conf"
sleep 1
python3 - <<'PY'
import imaplib
m = imaplib.IMAP4("127.0.0.1", 10143); m.login("tester", "secret")
for i in range(1, 401):
    promo = i % 4 != 0
    head = f"From: =?UTF-8?Q?Caf=C3=A9_{i%5}?= <news{i%5}@shop.example>\r\n" if promo else "From: City Power <bills@power.example>\r\n"
    head += f"Subject: {'20% off today' if promo else 'Your electricity bill is ready'}\r\nMessage-ID: <{i}@test>\r\n"
    if promo: head += "List-Unsubscribe: <mailto:x@shop.example>\r\n"
    m.append("INBOX", None, None, (head + "Content-Type: text/html\r\n\r\n<p>Amount due: $84.20</p><p>Due January 5</p>\r\n").encode())
print(m.select("INBOX"), m.capability()); m.logout()
PY
