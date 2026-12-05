module doc_comments;
import std::io;

int global;

<*   Short   doc.   *>
fn void a() {}

<*
Create a new window.
 Uses the title.

 Examples:
  - first item
  - second item

 ```c3
 fn void main()
 {
	window(1);
 }
 ```
   
@param [in]   name :   "The window title"
@param x:"Start x"
@require x >=0 : "x may not be negative"
@require [x] !$defined(x.y) ||| x > 0
@ensure return!=null
@return? io::EOF
*>
fn int* window(String name, int x) { return &global; }

struct Holder
{
		<*
		   The value.
		*>
	int value;
}

<* This single line doc comment is far too long to stay on one line once the maximum line length is applied *>
fn void long_one() {}
