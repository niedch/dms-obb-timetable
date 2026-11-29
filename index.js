import createOebbHafas from 'oebb-hafas'

const hafas = createOebbHafas('testing-hafas-client')

// id: '1131505',
// name: 'Blindenmarkt b.Amstetten',
// id: '1290401',
// name: 'Wien Hbf (U)',
//
//
//
// https://fahrplan.oebb.at/webapp/?context=TP&SID=A=1@O=Wien Hbf (U)@X=16377950@Y=48184986@U=81@L=1290401@p=1795698022@&ZID=A=1@O=Blindenmarkt b.Amstetten@X=14980038@Y=48125091@U=81@L=1131505@p=1795698022@&date=29.11.2026&time=13:22:44&timeSel=1&returnTimeSel=1&journeyProducts=7167&start=1&#!P|TP!H|308301





// const result = await hafas.locations('Hauptbahnhof Wien', {
//   result: 5
// })
// console.log(result)

const { journeys } = await hafas.journeys('1290401', '1131505', {results: 10})
console.log(journeys[0])
