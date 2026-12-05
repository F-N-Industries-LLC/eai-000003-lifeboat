import LifeboatUI

// The whole app lives in the LifeboatUI package (windows, menus, composition root) and in
// LifeboatCore (everything it knows and does). This target is the bundle around them.
//
//   Lifeboat                               the app
//   Lifeboat --demo                        the app on pretend browsers with invented data
//   Lifeboat --demo --snapshot <directory> draws every scene of the demo as PNG and quits
LifeboatApplication.main()
