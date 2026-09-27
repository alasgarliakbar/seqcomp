## Update

This is an update to the seqcomp package, previously accepted on CRAN as
version 0.1.0. This submission adds Sequential Model Confidence Set (SMCS)
functionality for evaluating three or more forecasters, including adaptive
betting-fraction extensions (aGRAPA, ONS-m) adapted from Waudby-Smith and
Ramdas (2024), and two new package vignettes.

## R CMD check results

0 errors | 0 warnings | 1 note

* The NOTE about being unable to verify the current time appears to be environment-specific.

## Reverse dependencies

There are currently no reverse dependencies for seqcomp on CRAN.

## URL checks

`urlchecker::url_check()` reports a 403 Forbidden response for two DOI links
in README.md:

https://doi.org/10.1287/opre.2021.0792
https://doi.org/10.1093/jrsssb/qkag066

The DOI resolves in a browser and via `curl -I` to the publisher page, but the
publisher/DOI endpoint appears to block automated URL checking. I have retained
the DOI because it is a scholarly reference for the package methodology.
