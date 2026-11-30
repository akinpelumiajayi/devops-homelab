# Dataset

California Housing, 1990 US Census, one row per census block group.

| Fact | Value |
|---|---|
| Rows | 20,640 |
| Features | 9 (8 numeric, 1 categorical) |
| Target | `median_house_value` in USD, capped at 500,001 |
| Known gaps | 207 nulls in `total_bedrooms` |
| SHA-256 | `8a3727f4cf54ac1a327f69b1d5b4db54c5834ea81c6e4efc0d163300022a685e` |

Source: Pace, R. K. and Barry, R. (1997), "Sparse Spatial Autoregressions", Statistics and Probability Letters 33, 291 to 297. This copy, with the added `ocean_proximity` column, comes from the handson-ml2 repository by Aurélien Géron.

`python data/fetch_data.py` downloads the file and checks the hash. CI runs it on every build.
