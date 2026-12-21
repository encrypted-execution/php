<?php
interface I {}
class Enum {}
class Status extends Enum implements I {}
echo get_parent_class(new Status), "\n";
