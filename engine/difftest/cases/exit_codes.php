<?php
register_shutdown_function(function () { echo "shutdown\n"; });
echo "a\n";
exit(3);
