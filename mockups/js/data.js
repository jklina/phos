/* Sample library. Names, dates and ratings are demo data; photos are licensed stock (assets/stock/credits.json). */
window.LIBRARY = {
  albums: [
    { id: 'coast', name: 'Coast', ids: ['coast', 'lagoon', 'dog', 'lighthouse', 'minou'] },
    { id: 'trails', name: 'Mountains and trails', ids: ['lake', 'matterhorn', 'camp', 'tent', 'fog', 'sunpines', 'trail', 'sunrisehike'] },
    { id: 'cities', name: 'Cities', ids: ['tokyo', 'rain', 'istanbul', 'alley', 'bikes', 'bluewall', 'market'] },
    { id: 'home', name: 'Around home', ids: ['cat', 'tabby', 'coffee', 'cappuccino', 'window', 'park'] }
  ],
  // id, width, height, title, place, date, rating, flag (1 pick, -1 reject), favorite
  photos: [
    ['coast', 1400, 2099, 'Waves on the rocks', 'Shore Acres, Oregon', '2026-12-20', 5, 1, 1],
    ['lake', 1400, 856, 'Lake at sunrise', 'Lago di Braies, Italy', '2026-09-14', 5, 1, 1],
    ['tokyo', 1000, 1250, 'Rainy side street', 'Tokyo, Japan', '2026-11-08', 4, 1, 0],
    ['tent', 1400, 877, 'Tent at first light', '', '2026-08-22', 4, 0, 0],
    ['window', 1000, 1500, 'By the window', '', '2026-12-13', 4, 1, 1],
    ['lighthouse', 1400, 933, 'Cliff lighthouse', 'Cabo Blanco, Spain', '2026-10-04', 3, 0, 0],
    ['fog', 1300, 1625, 'Pines in fog', '', '2026-10-25', 4, 0, 0],
    ['rain', 1400, 933, 'After the rain', '', '2026-11-09', 3, 0, 0],
    ['matterhorn', 1200, 1500, 'Matterhorn reflection', 'Zermatt, Switzerland', '2026-09-17', 5, 1, 1],
    ['cat', 1300, 2314, 'Evening sun', '', '2026-12-06', 3, 0, 1],
    ['market', 1300, 867, 'Fruit stand', '', '2026-07-19', 2, 0, 0],
    ['sunpines', 1300, 867, 'Sunrise through pines', '', '2026-10-25', 4, 0, 0],
    ['dog', 1400, 2100, 'Beach run', 'Huntington Beach, California', '2026-08-02', 4, 1, 1],
    ['alley', 1000, 1500, 'Alley in the sun', 'Rome, Italy', '2026-09-21', 4, 0, 0],
    ['bluewall', 1300, 867, 'Blue wall', '', '2026-07-11', 3, 0, 0],
    ['camp', 1100, 1650, 'Camp by the lake', '', '2026-08-23', 5, 1, 0],
    ['istanbul', 1200, 900, 'Night market', 'Istanbul, Türkiye', '2026-07-20', 3, 0, 0],
    ['minou', 1300, 1733, 'Petit Minou', 'Brittany, France', '2026-10-06', 4, 0, 0],
    ['coffee', 1200, 1800, 'Morning coffee', '', '2026-12-06', 0, 0, 0],
    ['sunrisehike', 1300, 1625, 'Ridge at sunrise', '', '2026-09-15', 4, 0, 0],
    ['bikes', 1000, 1333, 'Bike alley', 'Amsterdam, Netherlands', '2026-07-04', 0, 0, 0],
    ['tabby', 1300, 1950, 'Tabby on the sill', '', '2026-11-28', 2, 0, 0],
    ['lagoon', 1000, 1500, 'Laguna sunset', 'Laguna Beach, California', '2026-08-03', 0, 0, 0],
    ['trail', 866, 1300, 'Up the trail', '', '2026-08-22', 1, -1, 0],
    ['cappuccino', 1200, 1600, 'Two coffees', '', '2026-11-28', 0, -1, 0],
    ['park', 1000, 1711, 'In the park', '', '2026-12-13', 0, 0, 0]
  ]
};
window.PRESETS = [
  { name: 'Clean Daylight', group: 'Color', p: { exposure: .2, contrast: 12, highlights: -25, shadows: 22, vibrance: 18, clarity: 8 } },
  { name: 'Golden Hour', group: 'Color', p: { exposure: .15, temp: 32, tint: 6, contrast: 14, highlights: -20, vibrance: 22, hiHue: 40, hiAmt: 30, vignette: -14 } },
  { name: 'Coastal Cool', group: 'Color', p: { temp: -26, contrast: 16, shadows: 14, vibrance: 14, m4s: 25, m5s: 20, clarity: 18, dehaze: 14 } },
  { name: 'Deep Greens', group: 'Color', p: { contrast: 18, exposure: -.1, m2h: 45, m3h: 18, m3s: -18, m3l: -28, m2s: -20, shHue: 160, shAmt: 22 } },
  { name: 'Soft Pastel', group: 'Color', p: { exposure: .35, contrast: -28, highlights: -20, blacks: 40, saturation: -18, tint: 10 }, curve: [[0, .08], [.5, .56], [1, .96]] },
  { name: 'Warm Negative', group: 'Film', p: { temp: 14, contrast: 10, saturation: -8, shHue: 170, shAmt: 28, hiHue: 38, hiAmt: 42, grain: 28 }, curve: [[0, .05], [.25, .22], [.75, .8], [1, .97]] },
  { name: 'Faded Slide', group: 'Film', p: { contrast: 8, saturation: -22, temp: 8, grain: 22, shHue: 240, shAmt: 26 }, curve: [[0, .14], [.3, .3], [.75, .78], [1, .93]] },
  { name: 'Cross Blue', group: 'Film', p: { contrast: 28, saturation: 8, shHue: 215, shAmt: 62, hiHue: 58, hiAmt: 48, vignette: -20 } },
  { name: 'Expired Roll', group: 'Film', p: { exposure: .1, contrast: -8, saturation: -14, tint: 24, shHue: 300, shAmt: 36, hiHue: 70, hiAmt: 36, grain: 52 }, curve: [[0, .1], [.5, .52], [1, .94]] },
  { name: 'Silver', group: 'Black and white', p: { saturation: -100, contrast: 22, clarity: 22, grain: 16 } },
  { name: 'High Contrast', group: 'Black and white', p: { saturation: -100, contrast: 72, blacks: -40, whites: 26, clarity: 34 } },
  { name: 'Soft Gray', group: 'Black and white', p: { saturation: -100, contrast: -30, shadows: 30, highlights: -25 }, curve: [[0, .09], [.5, .54], [1, .95]] },
  { name: 'Red Filter', group: 'Black and white', p: { saturation: -100, contrast: 30, m0l: 45, m1l: 35, m5l: -65, m4l: -45, dehaze: 22 } },
  { name: 'Rain City', group: 'Mood', p: { exposure: -.15, temp: -18, contrast: 24, clarity: 26, shHue: 195, shAmt: 48, hiHue: 28, hiAmt: 34, vignette: -26 } },
  { name: 'Low Key', group: 'Mood', p: { exposure: -.55, contrast: 32, highlights: -18, blacks: -18, saturation: -14, vignette: -52 } },
  { name: 'Matte Evening', group: 'Mood', p: { exposure: -.1, contrast: -6, temp: 12, saturation: -16, hiHue: 20, hiAmt: 30, shHue: 250, shAmt: 30 }, curve: [[0, .12], [.3, .29], [1, .92]] }
];
