# nowfrog Wrapped — artwork credits

The yearly Wrapped pairs every page with a public-domain artwork, bundled in the app's asset catalog
(`App/Resources/Assets.xcassets/Wrapped/`). Only public-domain (or CC0) works are used. Files were downloaded once
from Wikimedia Commons, scaled to about 1600 px on the long side (JPEG, sRGB, metadata stripped).

## 2026 — Impressionism (`2026-impressionism`)

| Page | Asset | Work | Artist, year | Holding museum | Source (Wikimedia Commons) | License |
|---|---|---|---|---|---|---|
| Opening | `wrapped-2026-monet-impression-sunrise` | Impression, Sunrise | Claude Monet, 1872 | Musée Marmottan Monet, Paris | https://commons.wikimedia.org/wiki/File:Monet_-_Impression,_Sunrise.jpg | Public domain |
| TV Shows | `wrapped-2026-caillebotte-paris-street` | Paris Street; Rainy Day | Gustave Caillebotte, 1877 | Art Institute of Chicago | https://commons.wikimedia.org/wiki/File:Gustave_Caillebotte_-_Paris_Street;_Rainy_Day_-_Google_Art_Project.jpg | Public domain |
| Movies | `wrapped-2026-degas-absinthe` | In a Café (L'Absinthe) | Edgar Degas, 1875–76 | Musée d'Orsay, Paris | https://commons.wikimedia.org/wiki/File:Edgar_Degas_-_In_a_Caf%C3%A9_-_Google_Art_Project.jpg | Public domain |
| Music | `wrapped-2026-renoir-moulin-galette` | Bal du moulin de la Galette | Pierre-Auguste Renoir, 1876 | Musée d'Orsay, Paris | https://commons.wikimedia.org/wiki/File:Auguste_Renoir_-_Dance_at_Le_Moulin_de_la_Galette_-_Google_Art_Project.jpg | Public domain |
| Books | `wrapped-2026-cassatt-tea-table` | Lady at the Tea Table | Mary Cassatt, 1883–85 | The Metropolitan Museum of Art, New York | https://commons.wikimedia.org/wiki/File:Lady_at_the_Tea_Table_MET_DT516.jpg | CC0 (Met Open Access) |
| Games | `wrapped-2026-seurat-grande-jatte` | A Sunday on La Grande Jatte | Georges Seurat, 1884–86 | Art Institute of Chicago | https://commons.wikimedia.org/wiki/File:Georges_Seurat_-_A_Sunday_on_La_Grande_Jatte_--_1884_-_Google_Art_Project.jpg | Public domain |
| Busiest month | `wrapped-2026-monet-water-lilies` | Water Lilies | Claude Monet, 1906 | Art Institute of Chicago | https://commons.wikimedia.org/wiki/File:Claude_Monet_-_Water_Lilies_-_1933.1157_-_Art_Institute_of_Chicago.jpg | Public domain |
| Life | `wrapped-2026-pissarro-boulevard-montmartre` | The Boulevard Montmartre on a Winter Morning | Camille Pissarro, 1897 | The Metropolitan Museum of Art, New York | https://commons.wikimedia.org/wiki/File:The_Boulevard_Montmartre_on_a_Winter_Morning_MET_DT1906.jpg | CC0 (Met Open Access) |
| Words | `wrapped-2026-morisot-reading` | Reading (The Green Umbrella) | Berthe Morisot, 1873 | Cleveland Museum of Art | https://commons.wikimedia.org/wiki/File:Berthe_Morisot_-_Reading_-_1950.89_-_Cleveland_Museum_of_Art.tiff | Public domain (CMA Open Access) |
| Out in the world | `wrapped-2026-monet-rue-montorgueil` | The Rue Montorgueil, Celebration of June 30, 1878 | Claude Monet, 1878 | Musée d'Orsay, Paris | https://commons.wikimedia.org/wiki/File:Claude_Monet_-_The_Rue_Montorgueil_in_Paris._Celebration_of_June_30,_1878_-_Google_Art_Project.jpg | Public domain |
| Closing | `wrapped-2026-monet-luncheon-on-the-grass` | Luncheon on the Grass (central panel) | Claude Monet, 1865–66 | Musée d'Orsay, Paris | https://commons.wikimedia.org/wiki/File:Claude_Monet_-_Le_D%C3%A9jeuner_sur_l%27herbe,_partie_centrale.jpg | Public domain |

Edits: the two Met files were trimmed of a thin black border around the canvas; Seurat's own painted dotted border is
part of the work and kept. Water Lilies is 1360 px and the Pissarro 1440 px on the long side (canvas texture
compresses poorly).

Adding a theme: a new `Packages/NowfrogCore/Sources/NowfrogCore/Wrapped/Themes/<Name>Theme.swift`, registered in
`WrappedThemes.all` (never remove an old one: saved Wrapped are re-watched in their own theme), its images under
`Assets.xcassets/Wrapped/`, and a new section here.
