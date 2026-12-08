module contract_lines;

<*
 @require $defined(data[0]) &&& $Typeof(data[0]) == char :
 	"Input data must be a char slice, char array, or "
 	"string value."
 @require [data] data.len > 0 || data.len < 100000000 || data.len == 7 :
 	"Some long description of the requirement"
 @require check(data[0], data[1], data[2], data[3], data[4], data[5], data[6]) :
 	"Calls stay on the contract line"
*>
macro hash(data) => data.len;

macro bool check(a, b, c, d, e, f, g) => true;
