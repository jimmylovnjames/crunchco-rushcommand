/// InterSystems IRIS BI / SCO Analytics Cube for Warehouse Inventory Lot Expiration.
Class HolidayRush.Analytics.InventoryExpiryCube Extends %DeepSee.CubeDefinition [ DependsOn = SC.Data.ProductInventory ]
{

Parameter DOMAIN = "HolidayRush";

XData Cube [ XMLNamespace = "http://www.intersystems.com/deepsee" ]
{
<cube name="HolidayRushInventoryExpiry" displayName="Holiday Rush Inventory Expiry" sourceClass="SC.Data.ProductInventory" countMeasureName="LotCount">
  <dimension name="Product" displayName="Product">
    <hierarchy name="H1">
      <level name="ProductId" displayName="Product" sourceProperty="productId"/>
    </hierarchy>
  </dimension>
  <dimension name="Location" displayName="Location">
    <hierarchy name="H1">
      <level name="LocationId" displayName="Location" sourceProperty="siteLocationId"/>
    </hierarchy>
  </dimension>
  <dimension name="ExpiryStatus" displayName="Expiry Status (as of 2026-12-11)">
    <hierarchy name="H1">
      <level name="ExpiryBucket" displayName="Expiry Bucket" sourceExpression="##class(HolidayRush.Analytics.InventoryExpiryCube).ClassifyExpiry(%source.expirationDate)"/>
    </hierarchy>
  </dimension>
  <measure name="TotalQuantity" displayName="Total Units" sourceProperty="quantity" aggregate="SUM"/>
</cube>
}

ClassMethod ClassifyExpiry(expDate As %String = "") As %String
{
    If expDate="" Quit "NoExpiry"
    Set d = $Extract(expDate, 1, 10)
    If d'] "2026-12-10" Quit "Expired"
    If d'] "2026-12-31" Quit "ExpiringWithin3Weeks"
    If d'] "2027-02-09" Quit "Shippable3wTo60d"
    Quit "Safe60dPlus"
}

}
