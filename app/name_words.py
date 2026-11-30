"""Common words found in merchant names, for splitting a run-together name ("goldencanyon") into its words. Only
words of three letters or more: shorter pieces split too eagerly. The ledger's own names add to these
(bank_names.vocabulary)."""
WORDS = frozenset("""
about above academy ace act action active adventure air airline airport all alley allied american and angel animal
apple apparel arcade arena art arts athletic auto autos avenue back bagel bagels bait bake baked baker bakery bank bar
barber barbecue barn bath bay beach bean beans bear beauty bed beer bell belle best big bike bikes bird bistro black
blue board boat body book books boot boots bottle bottles boulder boutique bowl bowling box boy bread breakfast brew
brewery brewing brick bridge bright bros brother brothers brown buffalo burger burgers burrito bus butcher cab cafe
cake cakes camp candle candy cantina canyon capital car card care cars carwash cash castle cat cave center central
charge charging cheese chef cherry chicken child children china chocolate cinema circle city classic clean cleaners
clinic clock club coast coffee college comics community company cook cookie cookies cool corner cottage country county
cove craft crafts cream creek crown cuts daily dairy dance deli delivery dental depot design desert diamond diner direct
discount dog dogs donut donuts door down dragon dream drink drinks drive drug drugs dry eagle earth east eat eats
electric elite empire energy express eye eyes factory fair fairway falls family farm farms fashion fast field fifth
film filter fine fire first fish fit fitness five flag flower flowers fly food foods foot for forest fork fountain four
fox fresh friend front fruit fuel fun furniture game games garage garden gas gate general gift gifts glass gold golden
golf good gourmet grand green grill grocery ground group grove guitar gym hair hall hand happy harbor hardware harvest
haus head health heart high hill hills hobby home honey horse hospital hot hotel house hub hut ice inn iron island
jack java jewel jewelry joe joint juice jump just kid kids king kingdom kitchen knight lab lake land lane laundry lawn
leaf learning legend liberty life light lime line lion liquor liquors little live lodge lot lounge love lucky lunch
mail main mall man maple mar market mart master meadow meat medical mega metro mexican mile mill mini mint mission
mobile modern monkey moon motel motor motors mountain movie movies museum music nail nails nation natural nature new
night noodle noodles north oak ocean office oil old one online open orange organic outdoor outdoors outlet oven pacific
paint palace palm pantry paper park parking party pass pasta pastry patch peak pearl pet pets pharmacy phone photo
pie pier pine pink pit pizza pizzeria place plaza plus point pool pop post pot pottery prairie premium prime pro
pub public pump quick rail ranch range red rental repair rest restaurant ridge river road rock rocky room rose royal
run rush saloon salon sand school sea seafood second senior service services seven shack shake shell ship shoe shoes
shop shoppe shops show silver sky slice smart smile smoke snack soap soda soft solar soul soup south spa space spirit
spirits sport sports spot spring springs square star station steak steakhouse stone stop store story street studio sub
subs suite summit sun sundown super supply surf sushi sweet table taco tacos tap tavern taxi tea tech theater theatre
thrift ticket tickets tire tires toast tower town toy toys trade trading trail train travel tree tree tribe truck true
union united urban valley vapor vet video village vine vintage vision vista wash water wave way west western wheel
white wild wine wines wing wings winter wizard wolf wood woods world yard yoga zone zoo
""".split())
