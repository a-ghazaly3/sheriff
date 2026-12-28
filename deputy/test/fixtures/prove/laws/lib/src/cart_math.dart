/// Doubles [n].
int twice(int n) => n * 2;

/// Whether [n] is even.
bool isEven(int n) => n % 2 == 0;

/// A function with an optional parameter: not a model function.
int scaled(int n, [int by = 2]) => n * by;

/// A function on doubles: not a model function.
double half(double x) => x / 2;

/// A generic function: not a model function.
T identityOf<T>(T x) => x;

/// A top-level variable: not in the subset.
const limit = 100;
