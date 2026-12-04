<?php
// Usage: php minify_php.php file.php > out.php
$src = file_get_contents($argv[1]);
$out = '';
$addSpace = function () use (&$out) {
    if ($out !== '' && substr($out, -1) !== ' ') $out .= ' ';
};

foreach (token_get_all($src) as $t) {
    if (!is_array($t)) {
        $out .= $t;
        continue;
    }
    [$id, $text] = $t;
    switch ($id) {
        case T_COMMENT:
        case T_DOC_COMMENT:
        case T_WHITESPACE:
            $addSpace();
            break;
        case T_OPEN_TAG:
            $out .= (strpos($text, '<?php') === 0) ? '<?php ' : $text;
            break;
        default:
            $out .= $text; // strings, heredoc, inline HTML stay untouched
    }
}
echo $out;
