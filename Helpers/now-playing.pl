# Loads Brimbar's now playing helper into macOS's own perl, which is allowed to read
# the system Now Playing info. Usage: perl now-playing.pl /path/to/NowPlayingHelper.dylib
use strict;
use DynaLoader;
my $library = DynaLoader::dl_load_file($ARGV[0], 0) or die "load: " . DynaLoader::dl_error() . "\n";
my $symbol = DynaLoader::dl_find_symbol($library, "brimbar_now_playing") or die "symbol: " . DynaLoader::dl_error() . "\n";
DynaLoader::dl_install_xsub("main::now_playing", $symbol);
now_playing();
