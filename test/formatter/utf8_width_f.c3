module utf8_width;

<*
 éééééééééé éééééééééé éééééééééé
 @param a : "éééééééééé éééééééééé"
 @param b : "ééééé ééééé ééééé ééééé "
 	"ééééé ééééé"
*>
fn void f(String a, String b = "") {}

fn void main()
{
	f("éééééééééééééééééééééé");
	String a  = "éé"; // first
	String bb = "x";  // second
	switch (a)
	{
		case "éé":   f(a);
		case "xxxx": f(bb);
	}
}
