#include <iostream>
int add(int a, int b) {
    int result = a + b;
    return result;
}
int main() {
    int a[3] = {2,4,6};
    int m[2][2] = {{1,2},{3,4}};
    int sum = 0;
    std::cin >> sum;
    for(int i=0; i<3; ++i) {
        sum = add(sum,a[i]);
    }
    std::cout << sum << std::endl;
    return 0;
}
