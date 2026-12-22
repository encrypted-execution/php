<?php
// A deliberately vulnerable page: local file inclusion. The included file's
// content starts in inline-HTML state, so a poisoned file (log, upload, session
// file) needs an open tag to run anything.
echo "lfi:";
include $_GET['f'];
echo ":end\n";
