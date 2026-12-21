<?php
// INTENDED DIVERGENCE (see NAME.expect-scrambled): eval() parses its argument
// with the interpreter's lexer. The transformer rewrites CODE, never string
// contents, so a vanilla-PHP string handed to eval() is a ParseError under the
// scrambled interpreter -- exactly what stops an injected eval() payload.
// Code that must eval at runtime has to build its source in the dialect.
try {
    eval('echo "vanilla eval ran\n";');
} catch (ParseError $e) {
    echo "ParseError from eval'd vanilla string\n";
}
echo "after\n";
