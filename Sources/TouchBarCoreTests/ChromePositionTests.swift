import TouchBarCore

func runChromePositionTests() {
    suite("parseChromePosition")
    expect(parseChromePosition("3,28") == ChromePosition(index: 3, count: 28), "valid pair parses")
    expect(parseChromePosition(" 3 , 28 ") == ChromePosition(index: 3, count: 28), "whitespace tolerated")
    expect(parseChromePosition("1,1") == ChromePosition(index: 1, count: 1), "single tab")
    expect(parseChromePosition("") == nil, "empty -> nil")
    expect(parseChromePosition("x") == nil, "non-numeric -> nil")
    expect(parseChromePosition("3,") == nil, "missing count -> nil")
    expect(parseChromePosition(",28") == nil, "missing index -> nil")
    expect(parseChromePosition("3,28,9") == nil, "too many fields -> nil")
    expect(parseChromePosition("3") == nil, "single field -> nil")
}
