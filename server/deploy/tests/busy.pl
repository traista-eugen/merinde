# Holds the locks of Ubuntu's packages for a while, as a new server's own first updates do.
use Fcntl;
for my $name ("lib/dpkg/lock-frontend", "lib/apt/lists/lock") {
  open(my $f, ">", "/var/$name") or die;
  push @open, $f;
  my $lock = pack("s s l! l! i", F_WRLCK, 0, 0, 0, 0);
  fcntl($f, F_SETLK, $lock) or die;
}
sleep 25;
