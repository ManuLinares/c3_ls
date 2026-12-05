module directives;

struct Matrix   {
    int a;
    /* c3fmt off */
    int   b;   int c;
    /* c3fmt on */
    int    d;
}

fn void kept(int x) {
    int y   = x;
    // c3fmt off
    int[4] identity = {
        1, 0,
        0, 1,
    };
    if(y) {
        y= 2;
        // c3fmt on
        y   =   3;
    }
}

fn void to_end() {
    int a  = 1;
    // c3fmt off
    int    b   =     2;
}
