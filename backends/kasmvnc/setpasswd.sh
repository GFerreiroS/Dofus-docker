#!/usr/bin/expect -f
set timeout 10
set password [lindex $argv 0]
spawn vncpasswd -u dofus -w -r
expect "Password:"
send "$password\r"
expect "Verify:"
send "$password\r"
expect {
    "view-only password" {
        send "n\r"
        expect eof
    }
    eof {}
}
catch wait result
exit [lindex $result 3]
