Place one JSON file per offer in this folder.

Example file:

{
  "offerId": "publisher.offer",
  "specificPlanIdsLimitation": ["planA", "planB"]
}

Notes:
- File name can be any name ending with .json.
- If offerId is omitted, the file name (without .json) is used as the offer ID.
- Supported plan fields are: specificPlanIdsLimitation, planIds, or plans.
